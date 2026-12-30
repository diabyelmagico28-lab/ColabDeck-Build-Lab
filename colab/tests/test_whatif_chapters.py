import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import whatif_chapters as wc  # noqa: E402


class WhatIfChaptersTests(unittest.TestCase):
    def test_split_shots_into_chapters_never_cuts_mid_shot(self):
        # 10 shots, each 30s -> 300s total; target 75s -> chapters of 3 shots (90s), 3 shots (90s), 3 shots (90s), 1 shot (30s)
        shots = [{"start": i * 30.0, "end": (i + 1) * 30.0, "label": f"s{i+1}"} for i in range(10)]
        chapters = wc.split_shots_into_chapters(shots, total_duration=300.0, target_chapter_sec=75.0, fps=27)
        self.assertGreaterEqual(len(chapters), 3)
        # First chapter starts at 0, last ends at 300.0
        self.assertAlmostEqual(chapters[0]["start_sec"], 0.0)
        self.assertAlmostEqual(chapters[-1]["end_sec"], 300.0)
        # Every boundary is contiguous and matches a real shot boundary
        shot_bounds = {0.0, 300.0} | {s["start"] for s in shots} | {s["end"] for s in shots}
        covered_shots = []
        for idx, ch in enumerate(chapters):
            self.assertIn(ch["start_sec"], shot_bounds)
            self.assertIn(ch["end_sec"], shot_bounds)
            if idx > 0:
                self.assertAlmostEqual(ch["start_sec"], chapters[idx - 1]["end_sec"])
                self.assertEqual(ch["start_frame"], chapters[idx - 1]["end_frame"])
            self.assertEqual(ch["end_frame"] - ch["start_frame"], round((ch["end_sec"] - ch["start_sec"]) * 27))
            covered_shots.extend(range(ch["first_shot_idx"], ch["last_shot_idx"] + 1))
        self.assertEqual(covered_shots, list(range(10)))

    def test_manifest_save_and_resume_preserves_completed_chapters(self):
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            shots = [{"start": 0.0, "end": 40.0}, {"start": 40.0, "end": 90.0}]
            manifest = wc.build_or_load_manifest(
                out_dir=out_dir,
                film_name="demo",
                shots=shots,
                total_duration=90.0,
                width=1280,
                height=720,
                fps=27,
                target_chapter_sec=40.0,
                voice_profile="af_heart",
            )
            self.assertEqual(manifest["width"], 1280)
            self.assertEqual(manifest["height"], 720)
            self.assertEqual(manifest["fps"], 27)
            self.assertEqual(manifest["voice_profile"], "af_heart")
            self.assertEqual(len(manifest["chapters"]), 2)

            # Mark chapter 1 complete and persist
            ch1_file = out_dir / manifest["chapters"][0]["filename"]
            ch1_file.write_bytes(b"fake-mp4")
            wc.mark_chapter_status(out_dir, manifest, 1, "completed")

            # Reloading keeps chapter 1 completed and chapter 2 pending
            reloaded = wc.build_or_load_manifest(
                out_dir=out_dir,
                film_name="demo",
                shots=shots,
                total_duration=90.0,
                width=1280,
                height=720,
                fps=27,
                target_chapter_sec=40.0,
                voice_profile="af_heart",
            )
            self.assertEqual(reloaded["chapters"][0]["status"], "completed")
            self.assertEqual(reloaded["chapters"][1]["status"], "pending")
            self.assertEqual([c["index"] for c in wc.pending_chapters(reloaded)], [2])

    def test_gpu_flags_and_encoder_args(self):
        gpu_flags = wc.chromium_gpu_flag_sets(prefer_gpu=True)
        flat = [flag for grp in gpu_flags for flag in grp]
        self.assertTrue(any("gl-egl" in f or "vulkan" in f for f in flat))
        # SwiftShader remains the last fallback
        self.assertTrue(any("swiftshader" in f for f in gpu_flags[-1]))

        nvenc_args = wc.ffmpeg_video_encoder_args(has_nvenc=True, draft=False)
        self.assertIn("h264_nvenc", nvenc_args)
        cpu_args = wc.ffmpeg_video_encoder_args(has_nvenc=False, draft=True)
        self.assertIn("libx264", cpu_args)

    def test_build_merge_command_uses_single_master_audio_and_faststart(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            c1 = d / "chapter_01.mp4"
            c2 = d / "chapter_02.mp4"
            c1.write_bytes(b"1")
            c2.write_bytes(b"2")
            audio = d / "master_audio.wav"
            audio.write_bytes(b"a")
            out = d / "final_video.mp4"
            cmd, list_file = wc.build_ffmpeg_concat_command(
                ffmpeg_bin="ffmpeg",
                chapter_files=[c1, c2],
                master_audio=audio,
                output_file=out,
                total_duration=120.0,
            )
            self.assertTrue(list_file.is_file())
            self.assertIn("chapter_01.mp4", list_file.read_text(encoding="utf-8"))
            self.assertIn("copy", cmd)
            self.assertIn("+faststart", cmd)
            self.assertIn(str(audio), cmd)
            self.assertIn(str(out), cmd)

    def test_validate_film_name_blocks_traversal(self):
        self.assertEqual(wc.validate_film_name("my_story-01"), "my_story-01")
        for bad in ("", "../etc", "a/b", "a\\b", ".hidden", "bad name!"):
            with self.assertRaises(ValueError):
                wc.validate_film_name(bad)


if __name__ == "__main__":
    unittest.main()
