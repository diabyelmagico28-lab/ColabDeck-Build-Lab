"""Shot-aligned chapter rendering, GPU acceleration, and lossless merge helpers for What-If 3D videos."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

FILM_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")
MANIFEST_FILENAME = "chapters_manifest.json"
DEFAULT_WIDTH = 1280
DEFAULT_HEIGHT = 720
DEFAULT_FPS = 27
DEFAULT_TARGET_CHAPTER_SEC = 75.0


def validate_film_name(name: str) -> str:
    clean = (name or "").strip()
    if not FILM_NAME_RE.fullmatch(clean):
        raise ValueError("Invalid film name. Use 1-64 letters, digits, '-' or '_'.")
    return clean


def chromium_gpu_flag_sets(prefer_gpu: bool = True) -> List[List[str]]:
    swiftshader = ["--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"]
    if not prefer_gpu:
        return [swiftshader]
    return [
        ["--use-gl=angle", "--use-angle=gl-egl", "--enable-gpu", "--ignore-gpu-blocklist", "--no-sandbox"],
        ["--use-angle=vulkan", "--enable-features=Vulkan", "--enable-gpu", "--ignore-gpu-blocklist", "--no-sandbox"],
        ["--use-angle=gl", "--enable-gpu", "--ignore-gpu-blocklist", "--no-sandbox"],
        swiftshader,
    ]


def detect_nvenc(ffmpeg_bin: str = "ffmpeg") -> bool:
    try:
        proc = subprocess.run(
            [ffmpeg_bin, "-hide_banner", "-encoders"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        return proc.returncode == 0 and "h264_nvenc" in (proc.stdout or "")
    except (OSError, subprocess.SubprocessError):
        return False


def ffmpeg_video_encoder_args(has_nvenc: bool = False, draft: bool = False) -> List[str]:
    if has_nvenc:
        return [
            "-c:v", "h264_nvenc",
            "-preset", "p2" if draft else "p4",
            "-cq", "26" if draft else "19",
            "-bf", "0",
            "-g", "60",
            "-pix_fmt", "yuv420p",
        ]
    return [
        "-c:v", "libx264",
        "-preset", "veryfast" if draft else "fast",
        "-crf", "24" if draft else "18",
        "-bf", "0",
        "-g", "60",
        "-pix_fmt", "yuv420p",
    ]


def split_shots_into_chapters(
    shots: List[Dict[str, Any]],
    total_duration: float,
    target_chapter_sec: float = DEFAULT_TARGET_CHAPTER_SEC,
    fps: int = DEFAULT_FPS,
) -> List[Dict[str, Any]]:
    dur = max(0.1, float(total_duration))
    fps_i = max(12, min(60, int(fps)))
    target = max(15.0, min(300.0, float(target_chapter_sec)))

    if not shots:
        normalized_shots = [{"start": 0.0, "end": dur}]
    else:
        normalized_shots = []
        for idx, raw in enumerate(shots):
            start = max(0.0, float(raw.get("start", 0.0)))
            if "end" in raw and raw["end"] is not None:
                end = float(raw["end"])
            elif idx + 1 < len(shots):
                end = float(shots[idx + 1].get("start", dur))
            else:
                end = dur
            end = min(dur, max(start, end))
            normalized_shots.append({"start": start, "end": end})
        # Ensure contiguous start at 0 and end at total_duration
        normalized_shots[0]["start"] = 0.0
        normalized_shots[-1]["end"] = dur

    chapters: List[Dict[str, Any]] = []
    first_idx = 0
    ch_start = 0.0
    for idx, sh in enumerate(normalized_shots):
        ch_end = sh["end"]
        is_last = idx == len(normalized_shots) - 1
        span = ch_end - ch_start
        # Split strictly at shot boundaries when target duration is reached (or end of film)
        if span >= target or is_last:
            ch_index = len(chapters) + 1
            start_frame = round(ch_start * fps_i)
            end_frame = round(ch_end * fps_i)
            chapters.append({
                "index": ch_index,
                "filename": f"chapter_{ch_index:02d}.mp4",
                "first_shot_idx": first_idx,
                "last_shot_idx": idx,
                "start_sec": round(ch_start, 4),
                "end_sec": round(ch_end, 4),
                "start_frame": start_frame,
                "end_frame": end_frame,
                "duration_sec": round(ch_end - ch_start, 4),
                "status": "pending",
            })
            first_idx = idx + 1
            ch_start = ch_end
    return chapters


def _manifest_signature(
    shots: List[Dict[str, Any]],
    total_duration: float,
    width: int,
    height: int,
    fps: int,
    target_chapter_sec: float,
    voice_profile: str,
) -> str:
    blob = json.dumps(
        {
            "shots": shots,
            "total_duration": round(float(total_duration), 3),
            "width": int(width),
            "height": int(height),
            "fps": int(fps),
            "target_chapter_sec": round(float(target_chapter_sec), 2),
            "voice_profile": voice_profile,
        },
        sort_keys=True,
        ensure_ascii=False,
    ).encode("utf-8")
    return hashlib.sha256(blob).hexdigest()[:16]


def build_or_load_manifest(
    out_dir: Path,
    film_name: str,
    shots: List[Dict[str, Any]],
    total_duration: float,
    width: int = DEFAULT_WIDTH,
    height: int = DEFAULT_HEIGHT,
    fps: int = DEFAULT_FPS,
    target_chapter_sec: float = DEFAULT_TARGET_CHAPTER_SEC,
    voice_profile: str = "default",
    prefer_gpu: bool = True,
) -> Dict[str, Any]:
    clean_name = validate_film_name(film_name)
    out_dir.mkdir(parents=True, exist_ok=True)
    mpath = out_dir / MANIFEST_FILENAME
    sig = _manifest_signature(shots, total_duration, width, height, fps, target_chapter_sec, voice_profile)

    if mpath.is_file():
        try:
            existing = json.loads(mpath.read_text(encoding="utf-8"))
            if existing.get("signature") == sig and isinstance(existing.get("chapters"), list):
                # Verify completed chapter files still exist on disk
                changed = False
                for ch in existing["chapters"]:
                    fpath = out_dir / ch.get("filename", "")
                    if ch.get("status") == "completed" and not fpath.is_file():
                        ch["status"] = "pending"
                        changed = True
                if changed:
                    mpath.write_text(json.dumps(existing, ensure_ascii=False, indent=2), encoding="utf-8")
                return existing
        except Exception:
            pass

    chapters = split_shots_into_chapters(shots, total_duration, target_chapter_sec=target_chapter_sec, fps=fps)
    manifest: Dict[str, Any] = {
        "film_name": clean_name,
        "signature": sig,
        "width": int(width),
        "height": int(height),
        "fps": int(fps),
        "total_duration_sec": round(float(total_duration), 4),
        "target_chapter_sec": round(float(target_chapter_sec), 2),
        "voice_profile": voice_profile,
        "prefer_gpu": bool(prefer_gpu),
        "final_filename": "final_video.mp4",
        "created_at": time.time(),
        "updated_at": time.time(),
        "chapters": chapters,
    }
    mpath.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return manifest


def mark_chapter_status(out_dir: Path, manifest: Dict[str, Any], chapter_index: int, status: str) -> Dict[str, Any]:
    if status not in ("pending", "rendering", "completed", "failed"):
        raise ValueError(f"Unsupported chapter status: {status}")
    for ch in manifest.get("chapters", []):
        if int(ch.get("index", -1)) == int(chapter_index):
            ch["status"] = status
            break
    manifest["updated_at"] = time.time()
    (out_dir / MANIFEST_FILENAME).write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return manifest


def pending_chapters(manifest: Dict[str, Any]) -> List[Dict[str, Any]]:
    return [ch for ch in manifest.get("chapters", []) if ch.get("status") != "completed"]


def build_ffmpeg_concat_command(
    ffmpeg_bin: str,
    chapter_files: List[Path],
    master_audio: Optional[Path],
    output_file: Path,
    total_duration: Optional[float] = None,
) -> Tuple[List[str], Path]:
    if not chapter_files:
        raise ValueError("No chapter files provided for merge.")
    list_file = output_file.parent / "chapters_concat.txt"
    escaped_lines = []
    for cf in chapter_files:
        safe = cf.resolve().as_posix().replace("'", "'\\''")
        escaped_lines.append(f"file '{safe}'")
    list_file.write_text("\n".join(escaped_lines) + "\n", encoding="utf-8")

    cmd = [ffmpeg_bin, "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(list_file)]
    if master_audio is not None:
        cmd.extend(["-i", str(master_audio), "-map", "0:v:0", "-map", "1:a:0", "-c:a", "aac", "-b:a", "256k"])
    else:
        cmd.extend(["-map", "0:v:0"])
    cmd.extend(["-c:v", "copy"])
    if total_duration is not None and total_duration > 0:
        cmd.extend(["-t", f"{float(total_duration):.4f}"])
    cmd.extend(["-movflags", "+faststart", str(output_file)])
    return cmd, list_file


def merge_chapters_to_final(
    out_dir: Path,
    manifest: Dict[str, Any],
    master_audio: Optional[Path] = None,
    ffmpeg_bin: str = "ffmpeg",
) -> Dict[str, Any]:
    chapter_files: List[Path] = []
    missing: List[str] = []
    for ch in manifest.get("chapters", []):
        fp = out_dir / ch["filename"]
        if not fp.is_file() or fp.stat().st_size == 0:
            missing.append(ch["filename"])
        else:
            chapter_files.append(fp)
    if missing:
        raise ValueError(f"Missing chapter files before merge: {', '.join(missing)}")

    output_file = out_dir / manifest.get("final_filename", "final_video.mp4")
    cmd, list_file = build_ffmpeg_concat_command(
        ffmpeg_bin=ffmpeg_bin,
        chapter_files=chapter_files,
        master_audio=master_audio if (master_audio and master_audio.is_file()) else None,
        output_file=output_file,
        total_duration=manifest.get("total_duration_sec"),
    )
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=600, check=False)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or f"exit code {proc.returncode}")[:800]
        raise RuntimeError(f"FFmpeg merge failed: {err}")
    return {
        "final_file": output_file.name,
        "size_bytes": output_file.stat().st_size,
        "chapters_merged": len(chapter_files),
        "has_master_audio": bool(master_audio and master_audio.is_file()),
        "concat_list": list_file.name,
    }


def script_to_shots(script_text: str, words_per_sec: float = 2.4, max_shot_sec: float = 25.0) -> Tuple[List[Dict[str, Any]], float]:
    """Split a full script into timed shots without cutting sentences mid-line."""
    raw_lines = [ln.strip() for ln in (script_text or "").splitlines() if ln.strip()]
    if not raw_lines:
        raise ValueError("Script text cannot be empty.")
    chunks: List[str] = []
    wps = max(1.0, min(5.0, float(words_per_sec)))
    max_words = max(8, int(max_shot_sec * wps))
    for ln in raw_lines:
        words = ln.split()
        if len(words) <= max_words:
            chunks.append(ln)
        else:
            for i in range(0, len(words), max_words):
                chunks.append(" ".join(words[i : i + max_words]))
    shots: List[Dict[str, Any]] = []
    cursor = 0.0
    for idx, text in enumerate(chunks, start=1):
        wc_count = max(1, len(text.split()))
        dur = round(max(3.0, wc_count / wps), 3)
        shots.append({
            "index": idx,
            "start": round(cursor, 3),
            "end": round(cursor + dur, 3),
            "text": text,
        })
        cursor += dur
    return shots, round(cursor, 3)


def plan_auto_run(
    out_dir: Path,
    film_name: str,
    script_text: str,
    width: int = DEFAULT_WIDTH,
    height: int = DEFAULT_HEIGHT,
    fps: int = DEFAULT_FPS,
    target_chapter_sec: float = DEFAULT_TARGET_CHAPTER_SEC,
    voice_profile: str = "default",
    prefer_gpu: bool = True,
) -> Dict[str, Any]:
    """Create a complete persisted auto-run plan from a raw full script."""
    shots, total_duration = script_to_shots(script_text)
    manifest = build_or_load_manifest(
        out_dir=out_dir,
        film_name=film_name,
        shots=shots,
        total_duration=total_duration,
        width=width,
        height=height,
        fps=fps,
        target_chapter_sec=target_chapter_sec,
        voice_profile=voice_profile,
        prefer_gpu=prefer_gpu,
    )
    (out_dir / "script_shots.json").write_text(
        json.dumps({"shots": shots, "total_duration_sec": total_duration}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    status = {
        "film_name": manifest["film_name"],
        "state": "planned",
        "total_duration_sec": total_duration,
        "total_shots": len(shots),
        "total_chapters": len(manifest["chapters"]),
        "completed_chapters": sum(1 for c in manifest["chapters"] if c.get("status") == "completed"),
        "download_path": f"/api/whatif/download/{manifest['film_name']}",
        "updated_at": time.time(),
    }
    (out_dir / "run_status.json").write_text(json.dumps(status, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"status": status, "manifest": manifest, "shots": shots}


def get_run_status(out_dir: Path, film_name: str) -> Dict[str, Any]:
    clean = validate_film_name(film_name)
    mpath = out_dir / MANIFEST_FILENAME
    final_path = out_dir / "final_video.mp4"
    status_path = out_dir / "run_status.json"
    if not mpath.is_file():
        return {"film_name": clean, "state": "not_found", "ready": False}
    manifest = json.loads(mpath.read_text(encoding="utf-8"))
    total = len(manifest.get("chapters", []))
    done = sum(1 for c in manifest.get("chapters", []) if c.get("status") == "completed")
    ready = final_path.is_file() and not final_path.is_symlink() and final_path.stat().st_size > 0
    persisted: Dict[str, Any] = {}
    if status_path.is_file() and not status_path.is_symlink():
        try:
            loaded = json.loads(status_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                persisted = loaded
        except Exception:
            pass
    default_state = "completed" if ready else ("rendering" if done > 0 else "planned")
    state = "completed" if ready else str(persisted.get("state") or default_state)
    result: Dict[str, Any] = {
        "film_name": clean,
        "state": state,
        "ready": ready,
        "total_chapters": total,
        "completed_chapters": done,
        "width": manifest.get("width", DEFAULT_WIDTH),
        "height": manifest.get("height", DEFAULT_HEIGHT),
        "fps": manifest.get("fps", DEFAULT_FPS),
        "total_duration_sec": manifest.get("total_duration_sec", 0.0),
        "download_path": f"/api/whatif/download/{clean}" if ready else None,
        "size_bytes": final_path.stat().st_size if ready else 0,
    }
    if persisted.get("current_chapter") is not None:
        result["current_chapter"] = persisted.get("current_chapter")
    if persisted.get("error"):
        result["error"] = str(persisted.get("error"))[:500]
    return result


# ---------------------------------------------------------------------------
# Feature 2: Full Arabic support (voice presets + RTL SRT/ASS captions)
# ---------------------------------------------------------------------------

ARABIC_VOICE_PRESETS: Dict[str, Dict[str, Any]] = {
    "ar_male_narrator": {"lang": "ar", "provider": "edge_or_xtts", "gender": "male", "rate": "+0%", "description": "راوي عربي هادئ وواضح"},
    "ar_female_narrator": {"lang": "ar", "provider": "edge_or_xtts", "gender": "female", "rate": "+0%", "description": "راوية عربية طبيعية"},
    "ar_energetic": {"lang": "ar", "provider": "edge_or_xtts", "gender": "male", "rate": "+10%", "description": "صوت حماسي لفيديوهات ماذا لو"},
    "ar_calm": {"lang": "ar", "provider": "edge_or_xtts", "gender": "male", "rate": "-5%", "description": "صوت عميق وبطيء للقصص"},
}

HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
ASSET_ID_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]{0,47}$")


def _safe_hex(color: str, fallback: str = "#06B6D4") -> str:
    c = (color or "").strip()
    return c if HEX_COLOR_RE.fullmatch(c) else fallback


def format_srt_timestamp(seconds: float) -> str:
    ms_total = max(0, round(float(seconds) * 1000))
    hrs, rem = divmod(ms_total, 3_600_000)
    mins, rem = divmod(rem, 60_000)
    secs, ms = divmod(rem, 1000)
    return f"{hrs:02d}:{mins:02d}:{secs:02d},{ms:03d}"


def format_ass_timestamp(seconds: float) -> str:
    cs_total = max(0, round(float(seconds) * 100))
    hrs, rem = divmod(cs_total, 360_000)
    mins, rem = divmod(rem, 6_000)
    secs, cs = divmod(rem, 100)
    return f"{hrs:d}:{mins:02d}:{secs:02d}.{cs:02d}"


def generate_subtitles(
    shots: List[Dict[str, Any]],
    out_dir: Path,
    fmt: str = "srt",
    rtl: bool = True,
    font_name: str = "Noto Sans Arabic",
) -> Path:
    fmt_low = (fmt or "srt").strip().lower()
    if fmt_low not in ("srt", "ass"):
        raise ValueError("Subtitle format must be 'srt' or 'ass'.")
    out_dir.mkdir(parents=True, exist_ok=True)
    if fmt_low == "srt":
        blocks: List[str] = []
        idx = 1
        for sh in shots:
            text = str(sh.get("text", "")).strip()
            if not text:
                continue
            if rtl:
                text = f"\u2067{text}\u2069"
            start = format_srt_timestamp(float(sh.get("start", 0.0)))
            end = format_srt_timestamp(float(sh.get("end", 0.0)))
            blocks.append(f"{idx}\n{start} --> {end}\n{text}\n")
            idx += 1
        target = out_dir / "captions.srt"
        target.write_text("\n".join(blocks), encoding="utf-8")
        return target

    safe_font = re.sub(r"[,\\\r\n]", "", font_name or "Noto Sans Arabic").strip() or "Noto Sans Arabic"
    header = (
        "[Script Info]\n"
        "ScriptType: v4.00+\n"
        "PlayResX: 1280\n"
        "PlayResY: 720\n\n"
        "[V4+ Styles]\n"
        "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, "
        "Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, "
        "Alignment, MarginL, MarginR, MarginV, Encoding\n"
        f"Style: Default,{safe_font},38,&H00FFFFFF,&H0000FFFF,&H00000000,&H80000000,-1,0,0,0,100,100,0,0,1,3,1,2,40,40,36,178\n\n"
        "[Events]\n"
        "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
    )
    events: List[str] = []
    for sh in shots:
        text = str(sh.get("text", "")).replace("\r", " ").replace("\n", "\\N").strip()
        if not text:
            continue
        if rtl:
            text = f"\u2067{text}\u2069"
        start = format_ass_timestamp(float(sh.get("start", 0.0)))
        end = format_ass_timestamp(float(sh.get("end", 0.0)))
        events.append(f"Dialogue: 0,{start},{end},Default,,0,0,0,,{text}")
    target = out_dir / "captions.ass"
    target.write_text(header + "\n".join(events) + "\n", encoding="utf-8")
    return target


def build_subtitle_mux_command(
    ffmpeg_bin: str,
    video_file: Path,
    subtitle_file: Path,
    output_file: Path,
    burn_in: bool = False,
) -> List[str]:
    if burn_in:
        escaped_sub = subtitle_file.resolve().as_posix().replace("\\", "/").replace(":", "\\:").replace("'", "\\'")
        vf = f"ass='{escaped_sub}'" if subtitle_file.suffix.lower() == ".ass" else f"subtitles='{escaped_sub}'"
        return [
            ffmpeg_bin, "-y", "-v", "error", "-i", str(video_file),
            "-vf", vf, "-c:v", "libx264", "-preset", "fast", "-crf", "18",
            "-c:a", "copy", "-movflags", "+faststart", str(output_file),
        ]
    return [
        ffmpeg_bin, "-y", "-v", "error", "-i", str(video_file), "-i", str(subtitle_file),
        "-c:v", "copy", "-c:a", "copy", "-c:s", "mov_text",
        "-movflags", "+faststart", str(output_file),
    ]


# ---------------------------------------------------------------------------
# Feature 3: Custom characters and sets registry + safe JS generator
# ---------------------------------------------------------------------------

def save_custom_asset(out_dir: Path, kind: str, asset_id: str, spec: Dict[str, Any]) -> Dict[str, Any]:
    if kind not in ("character", "set"):
        raise ValueError("kind must be 'character' or 'set'.")
    clean_id = (asset_id or "").strip()
    if not ASSET_ID_RE.fullmatch(clean_id):
        raise ValueError("Invalid asset_id. Start with a letter and use letters, digits, '_'.")
    out_dir.mkdir(parents=True, exist_ok=True)
    reg_path = out_dir / "custom_assets.json"
    registry: Dict[str, Any] = {"characters": {}, "sets": {}}
    if reg_path.is_file():
        try:
            loaded = json.loads(reg_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                registry["characters"] = dict(loaded.get("characters") or {})
                registry["sets"] = dict(loaded.get("sets") or {})
        except Exception:
            pass
    bucket = "characters" if kind == "character" else "sets"
    clean_spec = {
        "name": str(spec.get("name", clean_id))[:60],
        "primary_color": _safe_hex(str(spec.get("primary_color", "#06B6D4"))),
        "secondary_color": _safe_hex(str(spec.get("secondary_color", "#0F172A")), "#0F172A"),
        "hair_color": _safe_hex(str(spec.get("hair_color", "#2C1B18")), "#2C1B18"),
        "scale": max(0.4, min(2.5, float(spec.get("scale", 1.0)))),
        "accessory": str(spec.get("accessory", ""))[:40],
        "description": str(spec.get("description", ""))[:200],
    }
    registry[bucket][clean_id] = clean_spec
    reg_path.write_text(json.dumps(registry, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"id": clean_id, "kind": kind, "spec": clean_spec, "js_snippet": render_custom_asset_js(kind, clean_id, clean_spec)}


def load_custom_assets(out_dir: Path) -> Dict[str, Any]:
    reg_path = out_dir / "custom_assets.json"
    if not reg_path.is_file():
        return {"characters": {}, "sets": {}}
    return json.loads(reg_path.read_text(encoding="utf-8"))


def render_custom_asset_js(kind: str, asset_id: str, spec: Dict[str, Any]) -> str:
    clean_id = (asset_id or "").strip()
    if not ASSET_ID_RE.fullmatch(clean_id):
        raise ValueError("Invalid asset_id.")
    payload = json.dumps(spec, ensure_ascii=False)
    if kind == "character":
        return f"export const CUSTOM_{clean_id.upper()} = Object.freeze({payload});\n"
    return f"export const SET_{clean_id.upper()} = Object.freeze({payload});\n"


# ---------------------------------------------------------------------------
# Feature 4: Camera choreography & parallel chapter batching
# ---------------------------------------------------------------------------

CAMERA_PRESETS: Tuple[str, ...] = (
    "establishing",
    "closeup",
    "orbit",
    "push_in",
    "pull_out",
    "pan_left",
    "pan_right",
    "handheld_shock",
)


def plan_camera_choreography(shots: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    planned: List[Dict[str, Any]] = []
    prev_cam = ""
    for idx, sh in enumerate(shots):
        txt = str(sh.get("text", "")).lower()
        if any(k in txt for k in ("!", "؟", "صدمة", "انفجار", "boom", "shock", "crash")):
            cam = "handheld_shock"
        elif idx == 0:
            cam = "establishing"
        elif any(k in txt for k in ("قال", "قالت", "شوف", "بص", "look", "said", "whisper")):
            cam = "closeup"
        else:
            cam = CAMERA_PRESETS[idx % (len(CAMERA_PRESETS) - 1)]
        if cam == prev_cam:
            cam = CAMERA_PRESETS[(CAMERA_PRESETS.index(cam) + 1) % len(CAMERA_PRESETS)]
        prev_cam = cam
        transition = "whip_pan" if cam == "handheld_shock" else ("crossfade" if idx % 4 == 0 and idx > 0 else "cut")
        enriched = dict(sh)
        enriched["camera"] = cam
        enriched["transition"] = transition
        planned.append(enriched)
    return planned


def plan_parallel_batches(manifest: Dict[str, Any], workers: int = 2) -> List[List[int]]:
    w = max(1, min(8, int(workers)))
    todo = [int(ch["index"]) for ch in pending_chapters(manifest)]
    return [todo[i : i + w] for i in range(0, len(todo), w)]


# ---------------------------------------------------------------------------
# Feature 5: Character & set lock (immutable visual consistency digest)
# ---------------------------------------------------------------------------

def _lock_digest(characters: Dict[str, Any], sets: Dict[str, Any]) -> str:
    raw = json.dumps({"characters": characters, "sets": sets}, sort_keys=True, ensure_ascii=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()[:20]


def lock_assets(out_dir: Path, characters: Dict[str, Any], sets: Dict[str, Any]) -> Dict[str, Any]:
    out_dir.mkdir(parents=True, exist_ok=True)
    digest = _lock_digest(characters, sets)
    payload = {"digest": digest, "characters": characters, "sets": sets, "locked_at": time.time()}
    (out_dir / "asset_lock.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    return payload


def verify_asset_lock(out_dir: Path, characters: Dict[str, Any], sets: Dict[str, Any]) -> Dict[str, Any]:
    lock_path = out_dir / "asset_lock.json"
    if not lock_path.is_file():
        return {"locked": False, "ok": True, "drifted": []}
    saved = json.loads(lock_path.read_text(encoding="utf-8"))
    drifted: List[str] = []
    for bucket, current in (("characters", characters), ("sets", sets)):
        old_b = saved.get(bucket) or {}
        for key in sorted(set(old_b) | set(current)):
            if old_b.get(key) != current.get(key):
                drifted.append(f"{bucket}.{key}")
    return {"locked": True, "ok": len(drifted) == 0, "digest": saved.get("digest"), "drifted": drifted}


# ---------------------------------------------------------------------------
# Feature 6: Dual output (16:9 main + 9:16 vertical Shorts)
# ---------------------------------------------------------------------------

def build_shorts_reframe_command(
    ffmpeg_bin: str,
    input_video: Path,
    output_video: Path,
    start_sec: float = 0.0,
    duration_sec: float = 55.0,
    speaker_x_ratio: float = 0.5,
    width: int = 720,
    height: int = 1280,
) -> List[str]:
    ratio = max(0.0, min(1.0, float(speaker_x_ratio)))
    dur = max(1.0, min(180.0, float(duration_sec)))
    start = max(0.0, float(start_sec))
    w = max(360, min(1080, int(width)))
    h = max(640, min(1920, int(height)))
    crop_expr = f"crop=ih*9/16:ih:(iw-ih*9/16)*{ratio:.3f}:0,scale={w}:{h}"
    return [
        ffmpeg_bin, "-y", "-v", "error",
        "-ss", f"{start:.3f}", "-t", f"{dur:.3f}",
        "-i", str(input_video),
        "-vf", crop_expr,
        "-c:v", "libx264", "-preset", "fast", "-crf", "20",
        "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(output_video),
    ]


def plan_shorts_clips(shots: List[Dict[str, Any]], max_clip_sec: float = 55.0, max_clips: int = 5) -> List[Dict[str, Any]]:
    if not shots:
        return []
    clips: List[Dict[str, Any]] = []
    start = float(shots[0].get("start", 0.0))
    for idx, sh in enumerate(shots):
        end = float(sh.get("end", start))
        is_last = idx == len(shots) - 1
        if (end - start) >= min(max_clip_sec, 45.0) or is_last:
            clips.append({
                "index": len(clips) + 1,
                "start_sec": round(start, 3),
                "end_sec": round(min(end, start + max_clip_sec), 3),
                "duration_sec": round(min(end - start, max_clip_sec), 3),
                "speaker_x_ratio": float(sh.get("speaker_x_ratio", 0.5)),
            })
            if len(clips) >= max(1, int(max_clips)):
                break
            start = end
    return clips


# ---------------------------------------------------------------------------
# Feature 7: YouTube Thumbnail + Metadata bundle
# ---------------------------------------------------------------------------

def build_youtube_metadata(
    title: str,
    script_text: str,
    manifest: Dict[str, Any],
    language: str = "ar",
) -> Dict[str, Any]:
    clean_title = re.sub(r"\s+", " ", (title or "What If Video")).strip()[:100]
    timestamps = format_youtube_timestamps(manifest)
    intro_lines = [ln.strip() for ln in (script_text or "").splitlines() if ln.strip()][:2]
    summary = " ".join(intro_lines)[:500]
    description = f"{summary}\n\n{timestamps}".strip()[:5000]
    base_tags = ["ماذا لو", "قصص", "انيميشن", "what if", "animation"] if language == "ar" else ["what if", "animation", "story", "3d cartoon"]
    words = [w.strip(".,!?؟:;()[]{}\"'") for w in re.findall(r"[\w\u0600-\u06FF]{4,24}", clean_title)]
    tags: List[str] = []
    used_len = 0
    for t in [*words, *base_tags]:
        tl = t.strip()
        if not tl or tl.lower() in {x.lower() for x in tags}:
            continue
        if used_len + len(tl) + 2 > 480:
            break
        tags.append(tl)
        used_len += len(tl) + 2
    return {"title": clean_title, "description": description, "tags": tags, "timestamps": timestamps}


def generate_thumbnail_png(
    frame_path: Path,
    output_path: Path,
    headline: str,
    accent_hex: str = "#06B6D4",
) -> Dict[str, Any]:
    from PIL import Image, ImageDraw, ImageFont

    if not frame_path.is_file() or frame_path.is_symlink():
        raise ValueError("Source frame not found.")
    with Image.open(frame_path) as src:
        img = src.convert("RGB").resize((1280, 720), Image.Resampling.LANCZOS)
    draw = ImageDraw.Draw(img, "RGBA")
    draw.rectangle([(0, 500), (1280, 720)], fill=(15, 23, 42, 215))
    accent = _safe_hex(accent_hex)
    rgb = tuple(int(accent[i : i + 2], 16) for i in (1, 3, 5))
    draw.rectangle([(0, 492), (1280, 500)], fill=(*rgb, 255))
    text = re.sub(r"\s+", " ", (headline or "").strip())[:64]
    font = ImageFont.load_default()
    draw.text((48, 560), text, fill=(255, 255, 255, 255), font=font)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(output_path, format="PNG")
    return {"file": output_path.name, "width": 1280, "height": 720, "size_bytes": output_path.stat().st_size}


# ---------------------------------------------------------------------------
# Feature 8: Single-shot re-render invalidation
# ---------------------------------------------------------------------------

def invalidate_shot(out_dir: Path, manifest: Dict[str, Any], shot_index: int) -> Dict[str, Any]:
    target_idx = int(shot_index)
    target_chapter: Optional[Dict[str, Any]] = None
    for ch in manifest.get("chapters", []):
        if int(ch["first_shot_idx"]) <= target_idx <= int(ch["last_shot_idx"]):
            target_chapter = ch
            break
    if target_chapter is None:
        raise ValueError(f"Shot index {target_idx} is outside all chapters.")
    target_chapter["status"] = "pending"
    ch_file = out_dir / target_chapter["filename"]
    if ch_file.is_file() and not ch_file.is_symlink():
        ch_file.unlink()
    final_file = out_dir / manifest.get("final_filename", "final_video.mp4")
    if final_file.is_file() and not final_file.is_symlink():
        final_file.unlink()
    manifest["updated_at"] = time.time()
    (out_dir / MANIFEST_FILENAME).write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return {
        "invalidated_chapter": target_chapter["index"],
        "filename": target_chapter["filename"],
        "cached_chapters": [c["index"] for c in manifest.get("chapters", []) if c.get("status") == "completed"],
    }


# ---------------------------------------------------------------------------
# Feature 9: Auto facial expressions & hand gestures (exact kit identifiers)
# ---------------------------------------------------------------------------

KIT_FACES: Tuple[str, ...] = (
    "calm", "happy", "joy", "smug", "flat", "worry", "scared", "shock",
    "strain", "mad", "focus", "sad", "sly", "awe", "sleepy", "warm",
)
KIT_HANDS: Tuple[str, ...] = ("rest", "open", "fist", "point", "grip", "stop", "pinch")


def classify_shot_acting(text: str) -> Dict[str, Any]:
    t = (text or "").lower()
    if any(k in t for k in ("صدمة", "مستحيل", "مفاجأة", "shock", "omg", "suddenly", "boom", "انفجار")):
        return {"face": "shock", "hand_left": "stop", "hand_right": "open", "intensity": 0.95}
    if any(k in t for k in ("خايف", "رعب", "خوف", "scared", "afraid", "run", "اهرب")):
        return {"face": "scared", "hand_left": "stop", "hand_right": "stop", "intensity": 0.9}
    if any(k in t for k in ("غضب", "زعلان", "عصب", "angry", "mad", "hate", "صرخ")):
        return {"face": "mad", "hand_left": "fist", "hand_right": "fist", "intensity": 0.9}
    if any(k in t for k in ("حزين", "بكاء", "sad", "cry", "lost", "مات")):
        return {"face": "sad", "hand_left": "rest", "hand_right": "rest", "intensity": 0.5}
    if any(k in t for k in ("مبروك", "فرح", "سعيد", "ضحك", "happy", "joy", "laugh", "amazing")):
        return {"face": "joy", "hand_left": "open", "hand_right": "open", "intensity": 0.85}
    if any(k in t for k in ("فكرة", "اكتشف", "سر", "سؤال", "secret", "discover", "think", "focus", "شوف")):
        return {"face": "focus", "hand_left": "rest", "hand_right": "point", "intensity": 0.7}
    if any(k in t for k in ("واو", "خيالي", "ضخم", "awe", "huge", "giant", "million")):
        return {"face": "awe", "hand_left": "open", "hand_right": "point", "intensity": 0.85}
    if any(k in t for k in ("نايم", "تعبان", "sleep", "tired")):
        return {"face": "sleepy", "hand_left": "rest", "hand_right": "rest", "intensity": 0.3}
    return {"face": "calm", "hand_left": "rest", "hand_right": "open", "intensity": 0.5}


def annotate_shots_with_acting(shots: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    out: List[Dict[str, Any]] = []
    for sh in shots:
        item = dict(sh)
        item["acting"] = classify_shot_acting(str(sh.get("text", "")))
        out.append(item)
    return out


# ---------------------------------------------------------------------------
# Feature 10: Auto SFX cues + FFmpeg music auto-ducking
# ---------------------------------------------------------------------------

KIT_SOUNDS: Tuple[str, ...] = (
    "whoosh", "swish", "pop", "ding", "thud", "boom", "crack", "debris", "crash", "tap",
    "knock", "click", "riser", "sparkle", "door", "slide", "steps", "boing", "engine", "alarm",
)


def plan_sfx_cues(shots: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    cues: List[Dict[str, Any]] = []
    for sh in shots:
        start = round(float(sh.get("start", 0.0)), 3)
        txt = str(sh.get("text", "")).lower()
        acting = sh.get("acting") or classify_shot_acting(txt)
        sound = "whoosh"
        gain = -8.0
        if any(k in txt for k in ("انفجار", "boom", "explosion")):
            sound, gain = "boom", -4.0
        elif any(k in txt for k in ("باب", "door")):
            sound, gain = "door", -6.0
        elif any(k in txt for k in ("انذار", "alarm", "ساعة", "timer")):
            sound, gain = "alarm", -7.0
        elif any(k in txt for k in ("عربية", "سيارة", "car", "engine")):
            sound, gain = "engine", -8.0
        elif acting.get("face") == "shock":
            sound, gain = "hit" if "hit" in KIT_SOUNDS else "boom", -6.0
        elif acting.get("face") in ("joy", "awe"):
            sound, gain = "sparkle", -7.0
        elif acting.get("face") == "focus":
            sound, gain = "ding", -9.0
        cues.append({"time_sec": start, "sound": sound, "gain_db": gain})
    return cues


def build_audio_ducking_command(
    ffmpeg_bin: str,
    voice_file: Path,
    music_file: Path,
    output_file: Path,
    music_gain: float = 0.22,
) -> List[str]:
    gain = max(0.05, min(1.0, float(music_gain)))
    fc = (
        f"[1:a]volume={gain:.2f}[bg];"
        "[bg][0:a]sidechaincompress=threshold=0.05:ratio=6:attack=30:release=300[ducked];"
        "[0:a][ducked]amix=inputs=2:duration=first:normalize=0[out]"
    )
    return [
        ffmpeg_bin, "-y", "-v", "error",
        "-i", str(voice_file), "-stream_loop", "-1", "-i", str(music_file),
        "-filter_complex", fc, "-map", "[out]",
        "-c:a", "pcm_s16le", str(output_file),
    ]


# ---------------------------------------------------------------------------
# Feature 11: Multi-node parallel chapter assignment (Colab + Kaggle)
# ---------------------------------------------------------------------------

def assign_chapters_to_nodes(manifest: Dict[str, Any], nodes: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    healthy = [n for n in nodes if n.get("healthy", True) and str(n.get("node_id", "")).strip()]
    if not healthy:
        raise ValueError("No healthy compute nodes available for dispatch.")
    buckets: List[Dict[str, Any]] = [
        {"node_id": str(n["node_id"]), "weight": max(1, int(round(float(n.get("vram_gb", 15.0) or 15.0) / 15.0))), "chapters": []}
        for n in healthy
    ]
    ring: List[int] = []
    for i, b in enumerate(buckets):
        ring.extend([i] * b["weight"])
    for pos, ch in enumerate(pending_chapters(manifest)):
        buckets[ring[pos % len(ring)]]["chapters"].append(int(ch["index"]))
    return [{"node_id": b["node_id"], "chapters": b["chapters"]} for b in buckets if b["chapters"]]


# ---------------------------------------------------------------------------
# Feature 12: Auto-QA pre-render frame inspector
# ---------------------------------------------------------------------------

def inspect_frame_qa(image_path: Path, expected_width: int = DEFAULT_WIDTH, expected_height: int = DEFAULT_HEIGHT) -> Dict[str, Any]:
    from PIL import Image, ImageStat

    if not image_path.is_file() or image_path.is_symlink():
        return {"ok": False, "issues": ["frame_missing"], "metrics": {}}
    try:
        with Image.open(image_path) as im:
            rgb = im.convert("RGB")
            w, h = rgb.size
            stat = ImageStat.Stat(rgb)
            mean_lum = sum(stat.mean) / 3.0
            std_lum = sum(stat.stddev) / 3.0
            top_strip = rgb.crop((0, 0, w, max(1, int(h * 0.04))))
            top_std = sum(ImageStat.Stat(top_strip).stddev) / 3.0
    except Exception as exc:
        return {"ok": False, "issues": [f"frame_unreadable:{type(exc).__name__}"], "metrics": {}}

    issues: List[str] = []
    if w != int(expected_width) or h != int(expected_height):
        issues.append(f"resolution_mismatch:{w}x{h}")
    if mean_lum < 8.0 and std_lum < 5.0:
        issues.append("black_frame")
    elif mean_lum > 248.0 and std_lum < 5.0:
        issues.append("blank_white_frame")
    if std_lum < 2.0 and not issues:
        issues.append("flat_solid_frame")
    return {
        "ok": len(issues) == 0,
        "issues": issues,
        "metrics": {"width": w, "height": h, "mean_luma": round(mean_lum, 2), "stddev": round(std_lum, 2), "top_edge_std": round(top_std, 2)},
    }


# ---------------------------------------------------------------------------
# Feature 13: Series Bible (channel identity + intro/outro assembly)
# ---------------------------------------------------------------------------

def save_series_bible(out_dir: Path, spec: Dict[str, Any]) -> Dict[str, Any]:
    out_dir.mkdir(parents=True, exist_ok=True)
    for key in ("intro_relpath", "outro_relpath", "logo_relpath"):
        val = str(spec.get(key, "") or "").strip()
        if val and (".." in val or val.startswith("/") or "\\" in val):
            raise ValueError(f"Unsafe path for {key}.")
    bible = {
        "channel_name": str(spec.get("channel_name", ""))[:80],
        "accent_color": _safe_hex(str(spec.get("accent_color", "#06B6D4"))),
        "bg_color": _safe_hex(str(spec.get("bg_color", "#0F172A")), "#0F172A"),
        "font_name": str(spec.get("font_name", "Noto Sans Arabic"))[:60],
        "intro_relpath": str(spec.get("intro_relpath", "") or "").strip()[:200],
        "outro_relpath": str(spec.get("outro_relpath", "") or "").strip()[:200],
        "logo_relpath": str(spec.get("logo_relpath", "") or "").strip()[:200],
        "updated_at": time.time(),
    }
    (out_dir / "series_bible.json").write_text(json.dumps(bible, ensure_ascii=False, indent=2), encoding="utf-8")
    return bible


def load_series_bible(out_dir: Path) -> Dict[str, Any]:
    path = out_dir / "series_bible.json"
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def build_series_assembly_command(
    ffmpeg_bin: str,
    intro_file: Optional[Path],
    main_video: Path,
    outro_file: Optional[Path],
    output_file: Path,
) -> Tuple[List[str], Path]:
    parts = [p for p in (intro_file, main_video, outro_file) if p is not None]
    list_file = output_file.parent / "series_concat.txt"
    lines = [f"file '{p.resolve().as_posix().replace(chr(39), chr(39) + chr(92) + chr(39) + chr(39))}'" for p in parts]
    list_file.write_text("\n".join(lines) + "\n", encoding="utf-8")
    cmd = [
        ffmpeg_bin, "-y", "-v", "error", "-f", "concat", "-safe", "0",
        "-i", str(list_file), "-c", "copy", "-movflags", "+faststart", str(output_file),
    ]
    return cmd, list_file


# ---------------------------------------------------------------------------
# Feature 14: Lossless Auto-Dubbing / multi-language track swap
# ---------------------------------------------------------------------------

def build_dub_mux_command(
    ffmpeg_bin: str,
    video_file: Path,
    dubbed_audio: Path,
    output_file: Path,
    subtitle_file: Optional[Path] = None,
    lang: str = "en",
) -> List[str]:
    clean_lang = re.sub(r"[^a-zA-Z]", "", (lang or "en"))[:3].lower() or "en"
    cmd = [ffmpeg_bin, "-y", "-v", "error", "-i", str(video_file), "-i", str(dubbed_audio)]
    if subtitle_file is not None:
        cmd.extend(["-i", str(subtitle_file), "-map", "0:v:0", "-map", "1:a:0", "-map", "2:s:0", "-c:s", "mov_text"])
        cmd.extend([f"-metadata:s:s:0", f"language={clean_lang}"])
    else:
        cmd.extend(["-map", "0:v:0", "-map", "1:a:0"])
    cmd.extend([
        "-c:v", "copy", "-c:a", "aac", "-b:a", "256k",
        f"-metadata:s:a:0", f"language={clean_lang}",
        "-movflags", "+faststart", str(output_file),
    ])
    return cmd


# ---------------------------------------------------------------------------
# Feature 15: External 3D models (.glb / .gltf) validation & loader snippet
# ---------------------------------------------------------------------------

def validate_glb_or_gltf(asset_path: Path, max_bytes: int = 25_000_000) -> Dict[str, Any]:
    if asset_path.is_symlink() or not asset_path.is_file():
        raise ValueError("3D asset must be a regular non-symlink file.")
    size = asset_path.stat().st_size
    if size <= 0 or size > max_bytes:
        raise ValueError("3D asset size is invalid or exceeds limit.")
    ext = asset_path.suffix.lower()
    if ext == ".glb":
        header = asset_path.read_bytes()[:12]
        if len(header) < 12 or header[:4] != b"glTF":
            raise ValueError("Invalid GLB binary header.")
        version = int.from_bytes(header[4:8], "little")
        if version != 2:
            raise ValueError(f"Unsupported GLB version: {version}")
        return {"format": "glb", "version": version, "size_bytes": size, "ok": True}
    if ext == ".gltf":
        doc = json.loads(asset_path.read_text(encoding="utf-8"))
        if not isinstance(doc, dict) or not isinstance(doc.get("asset"), dict):
            raise ValueError("Invalid glTF JSON structure.")
        return {"format": "gltf", "version": str(doc["asset"].get("version", "")), "size_bytes": size, "ok": True}
    raise ValueError("Only .glb and .gltf assets are supported.")


def render_gltf_loader_snippet(asset_url: str, name: str, position: Tuple[float, float, float] = (0.0, 0.0, 0.0), scale: float = 1.0) -> str:
    clean_name = re.sub(r"[^A-Za-z0-9_]", "_", name or "prop")[:40]
    url_js = json.dumps(asset_url)
    px, py, pz = (float(position[0]), float(position[1]), float(position[2]))
    sc = max(0.01, min(100.0, float(scale)))
    return (
        "import { GLTFLoader } from './three/GLTFLoader.js';\n"
        f"export async function load_{clean_name}(scene) {{\n"
        f"  const gltf = await new GLTFLoader().loadAsync({url_js});\n"
        f"  gltf.scene.position.set({px}, {py}, {pz});\n"
        f"  gltf.scene.scale.setScalar({sc});\n"
        "  scene.add(gltf.scene);\n"
        "  return gltf.scene;\n"
        "}\n"
    )


# ---------------------------------------------------------------------------
# Feature 16: Automatic YouTube chapter timestamps
# ---------------------------------------------------------------------------

def _fmt_yt_time(seconds: float, include_hours: bool = False) -> str:
    total = max(0, int(round(float(seconds))))
    hrs, rem = divmod(total, 3600)
    mins, secs = divmod(rem, 60)
    if include_hours or hrs > 0:
        return f"{hrs:02d}:{mins:02d}:{secs:02d}"
    return f"{mins:02d}:{secs:02d}"


def format_youtube_timestamps(manifest: Dict[str, Any], titles: Optional[List[str]] = None) -> str:
    chapters = manifest.get("chapters") or []
    if not chapters:
        return ""
    total_dur = float(manifest.get("total_duration_sec", 0.0))
    use_hours = total_dur >= 3600.0
    entries: List[Tuple[float, str]] = []
    for idx, ch in enumerate(chapters):
        start = 0.0 if idx == 0 else float(ch.get("start_sec", 0.0))
        label = (titles[idx].strip() if (titles and idx < len(titles) and titles[idx].strip()) else f"الفصل {idx + 1}")
        if entries and (start - entries[-1][0]) < 10.0:
            continue
        entries.append((start, label))
    if not entries:
        return ""
    entries[0] = (0.0, entries[0][1])
    return "\n".join(f"{_fmt_yt_time(t, include_hours=use_hours)} {label}" for t, label in entries)


# ---------------------------------------------------------------------------
# Safe what-if-kit installation & GPU / 720p @ 27fps configuration patcher
# ---------------------------------------------------------------------------

KIT_GPU_MARKER = "# COLABDECK_GPU_CONFIG"


def _is_zip_symlink(info: Any) -> bool:
    import stat

    mode = (int(getattr(info, "external_attr", 0)) >> 16) & 0o170000
    return mode == stat.S_IFLNK


def _validate_zip_member_relpath(raw_name: str) -> Optional[Tuple[str, ...]]:
    if not raw_name or "\x00" in raw_name:
        raise ValueError("Archive contains an invalid member name.")
    normalized = raw_name.replace("\\", "/")
    if normalized.startswith("/") or re.match(r"^[A-Za-z]:/", normalized):
        raise ValueError(f"Archive contains an absolute path: {raw_name}")
    parts = [p for p in normalized.split("/") if p]
    if not parts:
        return None
    if any(p in (".", "..") for p in parts):
        raise ValueError(f"Archive contains unsafe path traversal: {raw_name}")
    return tuple(parts)


def install_whatif_kit_zip(
    zip_path: Path,
    dest_dir: Path,
    max_files: int = 2000,
    max_total_bytes: int = 250_000_000,
    max_zip_bytes: int = 120_000_000,
) -> Dict[str, Any]:
    import shutil
    import zipfile

    if zip_path.is_symlink() or not zip_path.is_file():
        raise ValueError("Kit archive must be a regular non-symlink file.")
    if zip_path.stat().st_size > max_zip_bytes:
        raise ValueError("Kit archive exceeds maximum allowed size.")

    dest_root = dest_dir.resolve()
    with zipfile.ZipFile(zip_path, "r") as zf:
        infos = zf.infolist()
        if len(infos) > max_files:
            raise ValueError(f"Archive contains too many entries ({len(infos)} > {max_files}).")

        validated: List[Tuple[zipfile.ZipInfo, Tuple[str, ...]]] = []
        declared_total = 0
        for info in infos:
            if _is_zip_symlink(info):
                raise ValueError(f"Archive contains forbidden symlink: {info.filename}")
            parts = _validate_zip_member_relpath(info.filename)
            if not parts:
                continue
            declared_total += max(0, int(info.file_size))
            if declared_total > max_total_bytes:
                raise ValueError("Archive uncompressed size exceeds allowed limit.")
            if not info.is_dir():
                validated.append((info, parts))

        if not validated:
            raise ValueError("Archive contains no extractable files.")

        first_segments = {p[0] for _, p in validated}
        strip_prefix = len(first_segments) == 1 and all(len(p) >= 2 for _, p in validated)

        if dest_dir.is_symlink():
            raise ValueError("Destination directory must not be a symlink.")
        if dest_root.exists():
            shutil.rmtree(dest_root)
        dest_root.mkdir(parents=True, exist_ok=True)

        written_bytes = 0
        extracted_files = 0
        try:
            for info, parts in validated:
                rel_parts = parts[1:] if strip_prefix else parts
                target = (dest_root.joinpath(*rel_parts)).resolve()
                try:
                    target.relative_to(dest_root)
                except ValueError as exc:
                    raise ValueError(f"Archive member escapes target directory: {info.filename}") from exc
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info, "r") as src, target.open("wb") as out:
                    while True:
                        chunk = src.read(65536)
                        if not chunk:
                            break
                        written_bytes += len(chunk)
                        if written_bytes > max_total_bytes:
                            raise ValueError("Archive extracted payload exceeds allowed limit.")
                        out.write(chunk)
                extracted_files += 1
        except Exception:
            shutil.rmtree(dest_root, ignore_errors=True)
            raise

    return {
        "installed_dir": str(dest_root),
        "files_extracted": extracted_files,
        "bytes_extracted": written_bytes,
    }


def _safe_kit_file(kit_root: Path, rel_path: str) -> Optional[Path]:
    candidate = kit_root / rel_path
    if candidate.is_symlink() or not candidate.is_file():
        return None
    resolved = candidate.resolve()
    try:
        resolved.relative_to(kit_root.resolve())
    except ValueError as exc:
        raise ValueError(f"Unsafe kit file path: {rel_path}") from exc
    return resolved


def patch_whatif_kit_config(
    kit_dir: Path,
    width: int = DEFAULT_WIDTH,
    height: int = DEFAULT_HEIGHT,
    fps: int = DEFAULT_FPS,
    prefer_gpu: bool = True,
) -> Dict[str, Any]:
    if kit_dir.is_symlink() or not kit_dir.is_dir():
        raise ValueError("what-if-kit is not installed yet. Upload/extract the kit zip first.")

    w = max(320, min(3840, int(width)))
    h = max(240, min(2160, int(height)))
    f = max(12, min(60, int(fps)))
    patched: List[str] = []

    kit_py = _safe_kit_file(kit_dir, "tools/kit.py")
    if kit_py is not None:
        text = kit_py.read_text(encoding="utf-8")
        new_text = re.sub(r"(?m)^(FPS\s*=\s*)\d+", rf"\g<1>{f}", text)
        if new_text != text:
            kit_py.write_text(new_text, encoding="utf-8")
            patched.append("tools/kit.py")

    core_js = _safe_kit_file(kit_dir, "engine/core.js")
    if core_js is not None:
        text = core_js.read_text(encoding="utf-8")
        new_text = re.sub(
            r"(export\s+const\s+W\s*=\s*)\d+(\s*,\s*H\s*=\s*)\d+(\s*,\s*FPS\s*=\s*)\d+",
            rf"\g<1>{w}\g<2>{h}\g<3>{f}",
            text,
        )
        if new_text != text:
            core_js.write_text(new_text, encoding="utf-8")
            patched.append("engine/core.js")

    render_py = _safe_kit_file(kit_dir, "tools/render.py")
    if render_py is not None:
        text = render_py.read_text(encoding="utf-8")
        if KIT_GPU_MARKER not in text:
            flags_json = json.dumps(chromium_gpu_flag_sets(prefer_gpu=prefer_gpu))
            snippet = (
                f"\n{KIT_GPU_MARKER}\n"
                f"COLABDECK_WIDTH = {w}\n"
                f"COLABDECK_HEIGHT = {h}\n"
                f"COLABDECK_FPS = {f}\n"
                f"COLABDECK_CHROMIUM_FLAG_SETS = {flags_json}\n"
                "COLABDECK_NVENC_ENCODER_ARGS = ['-c:v', 'h264_nvenc', '-preset', 'p4', '-cq', '19', '-bf', '0']\n"
            )
            render_py.write_text(text.rstrip() + "\n" + snippet, encoding="utf-8")
            patched.append("tools/render.py")

    status = get_whatif_kit_status(kit_dir)
    status["patched_files"] = patched
    return status


def get_whatif_kit_status(kit_dir: Path) -> Dict[str, Any]:
    if kit_dir.is_symlink() or not kit_dir.is_dir():
        return {
            "installed": False,
            "width": None,
            "height": None,
            "fps": None,
            "gpu_configured": False,
            "files": [],
            "message": "what-if-kit is not installed yet.",
        }

    found_files: List[str] = []
    width: Optional[int] = None
    height: Optional[int] = None
    fps: Optional[int] = None
    gpu_configured = False

    kit_py = _safe_kit_file(kit_dir, "tools/kit.py")
    if kit_py is not None:
        found_files.append("tools/kit.py")
        m = re.search(r"(?m)^FPS\s*=\s*(\d+)", kit_py.read_text(encoding="utf-8"))
        if m:
            fps = int(m.group(1))

    core_js = _safe_kit_file(kit_dir, "engine/core.js")
    if core_js is not None:
        found_files.append("engine/core.js")
        m = re.search(r"export\s+const\s+W\s*=\s*(\d+)\s*,\s*H\s*=\s*(\d+)\s*,\s*FPS\s*=\s*(\d+)", core_js.read_text(encoding="utf-8"))
        if m:
            width, height, fps = int(m.group(1)), int(m.group(2)), int(m.group(3))

    render_py = _safe_kit_file(kit_dir, "tools/render.py")
    if render_py is not None:
        found_files.append("tools/render.py")
        gpu_configured = KIT_GPU_MARKER in render_py.read_text(encoding="utf-8")

    return {
        "installed": bool(found_files),
        "width": width,
        "height": height,
        "fps": fps,
        "gpu_configured": gpu_configured,
        "files": found_files,
        "message": "Ready." if found_files else "what-if-kit directory is incomplete.",
    }


def _write_run_status(out_dir: Path, payload: Dict[str, Any]) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    tmp = out_dir / "run_status.json.tmp"
    target = out_dir / "run_status.json"
    data = dict(payload)
    data["updated_at"] = time.time()
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(target)


def _default_chapter_runner(
    chapter: Dict[str, Any],
    output_path: Path,
    manifest: Dict[str, Any],
    kit_dir: Path,
) -> None:
    render_script = _safe_kit_file(kit_dir, "tools/render.py")
    if render_script is None:
        raise ValueError("what-if-kit/tools/render.py is missing.")
    import sys

    cmd = [
        sys.executable,
        str(render_script),
        "--out", str(output_path),
        "--start", str(chapter["start_sec"]),
        "--end", str(chapter["end_sec"]),
        "--width", str(manifest.get("width", DEFAULT_WIDTH)),
        "--height", str(manifest.get("height", DEFAULT_HEIGHT)),
        "--fps", str(manifest.get("fps", DEFAULT_FPS)),
    ]
    proc = subprocess.run(cmd, cwd=str(kit_dir), capture_output=True, text=True, timeout=1800, check=False)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()[:360]
        raise RuntimeError(f"Chapter {chapter['index']} render failed: {err}")
    if not output_path.is_file() or output_path.stat().st_size <= 0:
        raise RuntimeError(f"Chapter {chapter['index']} produced no output file.")


def run_chapter_render_pipeline(
    out_dir: Path,
    manifest: Dict[str, Any],
    kit_dir: Path,
    master_audio: Optional[Path] = None,
    ffmpeg_bin: str = "ffmpeg",
    chapter_runner: Optional[Any] = None,
    merger: Optional[Any] = None,
) -> Dict[str, Any]:
    """Render all pending chapters sequentially, resume safely, and auto-merge into final_video.mp4."""
    if chapter_runner is None and _safe_kit_file(kit_dir, "tools/render.py") is None:
        raise ValueError("what-if-kit is not installed yet. Configure/upload the kit zip first.")

    film_name = validate_film_name(str(manifest.get("film_name", "whatif_story")))
    runner = chapter_runner or _default_chapter_runner
    merge_fn = merger or merge_chapters_to_final
    total = len(manifest.get("chapters", []))

    try:
        for ch in pending_chapters(manifest):
            idx = int(ch["index"])
            done_so_far = sum(1 for c in manifest.get("chapters", []) if c.get("status") == "completed")
            _write_run_status(out_dir, {
                "film_name": film_name,
                "state": "rendering",
                "current_chapter": idx,
                "completed_chapters": done_so_far,
                "total_chapters": total,
            })
            out_path = out_dir / str(ch["filename"])
            runner(ch, out_path, manifest, kit_dir)
            mark_chapter_status(out_dir, manifest, idx, "completed")

        _write_run_status(out_dir, {
            "film_name": film_name,
            "state": "merging",
            "current_chapter": None,
            "completed_chapters": total,
            "total_chapters": total,
        })
        merge_result = merge_fn(out_dir, manifest, master_audio, ffmpeg_bin)
        _write_run_status(out_dir, {
            "film_name": film_name,
            "state": "completed",
            "current_chapter": None,
            "completed_chapters": total,
            "total_chapters": total,
            "download_path": f"/api/whatif/download/{film_name}",
            "size_bytes": merge_result.get("size_bytes", 0),
        })
        return get_run_status(out_dir, film_name)
    except Exception as exc:
        done_now = sum(1 for c in manifest.get("chapters", []) if c.get("status") == "completed")
        _write_run_status(out_dir, {
            "film_name": film_name,
            "state": "failed",
            "completed_chapters": done_now,
            "total_chapters": total,
            "error": str(exc)[:400],
        })
        raise


