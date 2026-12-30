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
