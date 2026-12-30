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

    def test_feature1_auto_run_from_full_script(self):
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            script = "\n".join(f"Line {i}: " + ("word " * 40) for i in range(6))
            res = wc.plan_auto_run(out_dir, "full_story", script, width=1280, height=720, fps=27, target_chapter_sec=40.0)
            self.assertGreaterEqual(len(res["shots"]), 6)
            self.assertGreaterEqual(len(res["manifest"]["chapters"]), 2)
            st = wc.get_run_status(out_dir, "full_story")
            self.assertEqual(st["state"], "planned")
            self.assertFalse(st["ready"])
            (out_dir / "final_video.mp4").write_bytes(b"mp4")
            st2 = wc.get_run_status(out_dir, "full_story")
            self.assertEqual(st2["state"], "completed")
            self.assertTrue(st2["ready"])

    def test_feature2_arabic_voices_and_rtl_subtitles(self):
        self.assertIn("ar_male_narrator", wc.ARABIC_VOICE_PRESETS)
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            shots = [{"start": 0.0, "end": 4.5, "text": "مرحبا بكم في قصة جديدة"}]
            srt = wc.generate_subtitles(shots, d, fmt="srt", rtl=True)
            ass = wc.generate_subtitles(shots, d, fmt="ass", rtl=True)
            self.assertIn("\u2067مرحبا", srt.read_text(encoding="utf-8"))
            self.assertIn("00:00:00,000 --> 00:00:04,500", srt.read_text(encoding="utf-8"))
            self.assertIn(",178", ass.read_text(encoding="utf-8"))
            cmd_soft = wc.build_subtitle_mux_command("ffmpeg", d / "in.mp4", srt, d / "out.mp4", burn_in=False)
            self.assertIn("mov_text", cmd_soft)
            cmd_burn = wc.build_subtitle_mux_command("ffmpeg", d / "in.mp4", ass, d / "out2.mp4", burn_in=True)
            self.assertTrue(any("ass=" in c for c in cmd_burn))

    def test_feature3_custom_assets_and_safe_js(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            res = wc.save_custom_asset(d, "character", "my_hero", {"name": "Hero's \"X\"", "primary_color": "#ff0055", "scale": 9.0})
            self.assertEqual(res["spec"]["scale"], 2.5)
            self.assertIn("CUSTOM_MY_HERO", res["js_snippet"])
            self.assertIn("Object.freeze(", res["js_snippet"])
            loaded = wc.load_custom_assets(d)
            self.assertIn("my_hero", loaded["characters"])
            with self.assertRaises(ValueError):
                wc.save_custom_asset(d, "character", "../evil", {})

    def test_feature4_camera_choreography_and_parallel_batches(self):
        shots = [{"text": "intro"}, {"text": "قال بص هنا"}, {"text": "صدمة!"}, {"text": "صدمة!"}, {"text": "end"}]
        planned = wc.plan_camera_choreography(shots)
        self.assertEqual(planned[0]["camera"], "establishing")
        self.assertEqual(planned[1]["camera"], "closeup")
        self.assertEqual(planned[2]["camera"], "handheld_shock")
        self.assertNotEqual(planned[2]["camera"], planned[3]["camera"])
        manifest = {"chapters": [{"index": i, "status": "pending"} for i in range(1, 6)]}
        self.assertEqual(wc.plan_parallel_batches(manifest, workers=2), [[1, 2], [3, 4], [5]])

    def test_feature5_asset_lock_detects_drift(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            chars = {"hero": {"color": "#00ff00"}}
            sets = {"room": {"wall": "#ffffff"}}
            wc.lock_assets(d, chars, sets)
            self.assertTrue(wc.verify_asset_lock(d, chars, sets)["ok"])
            drifted = wc.verify_asset_lock(d, {"hero": {"color": "#ff0000"}}, sets)
            self.assertFalse(drifted["ok"])
            self.assertIn("characters.hero", drifted["drifted"])

    def test_feature6_shorts_reframe_and_clip_plan(self):
        cmd = wc.build_shorts_reframe_command("ffmpeg", Path("in.mp4"), Path("short.mp4"), start_sec=5.0, duration_sec=40.0, speaker_x_ratio=0.3)
        self.assertTrue(any("crop=ih*9/16:ih" in c and "scale=720:1280" in c for c in cmd))
        shots = [{"start": i * 20.0, "end": (i + 1) * 20.0} for i in range(6)]
        clips = wc.plan_shorts_clips(shots, max_clip_sec=55.0, max_clips=2)
        self.assertEqual(len(clips), 2)

    def test_feature7_thumbnail_and_youtube_metadata(self):
        from PIL import Image
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            src = d / "frame.png"
            out = d / "thumb.png"
            Image.new("RGB", (640, 360), (20, 40, 80)).save(src)
            info = wc.generate_thumbnail_png(src, out, "What if?")
            self.assertEqual((info["width"], info["height"]), (1280, 720))
            self.assertTrue(out.is_file())
            manifest = {"total_duration_sec": 120.0, "chapters": [{"index": 1, "start_sec": 0.0}, {"index": 2, "start_sec": 60.0}]}
            meta = wc.build_youtube_metadata("ماذا لو اختفى الكهرباء؟", "قصة قصيرة\nتفاصيل", manifest, language="ar")
            self.assertIn("00:00", meta["timestamps"])
            self.assertIn("01:00", meta["timestamps"])
            self.assertLessEqual(len(meta["title"]), 100)

    def test_feature8_invalidate_single_shot(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            shots = [{"start": 0.0, "end": 40.0}, {"start": 40.0, "end": 80.0}]
            m = wc.build_or_load_manifest(d, "inv", shots, 80.0, target_chapter_sec=40.0)
            for ch in m["chapters"]:
                (d / ch["filename"]).write_bytes(b"mp4")
                wc.mark_chapter_status(d, m, ch["index"], "completed")
            (d / "final_video.mp4").write_bytes(b"final")
            res = wc.invalidate_shot(d, m, shot_index=1)
            self.assertEqual(res["invalidated_chapter"], 2)
            self.assertEqual(res["cached_chapters"], [1])
            self.assertTrue((d / "chapter_01.mp4").is_file())
            self.assertFalse((d / "chapter_02.mp4").is_file())
            self.assertFalse((d / "final_video.mp4").is_file())

    def test_feature9_acting_classifier_uses_exact_kit_enums(self):
        for txt in ("صدمة كبيرة", "خايف جدا", "غضب", "حزين", "مبروك", "اكتشف سر", "واو ضخم", "نايم", "عادي"):
            act = wc.classify_shot_acting(txt)
            self.assertIn(act["face"], wc.KIT_FACES)
            self.assertIn(act["hand_left"], wc.KIT_HANDS)
            self.assertIn(act["hand_right"], wc.KIT_HANDS)
        ann = wc.annotate_shots_with_acting([{"text": "صدمة"}])
        self.assertEqual(ann[0]["acting"]["face"], "shock")

    def test_feature10_sfx_and_audio_ducking(self):
        cues = wc.plan_sfx_cues([{"start": 0.0, "text": "انفجار"}, {"start": 5.0, "text": "فتح الباب"}])
        self.assertEqual(cues[0]["sound"], "boom")
        self.assertEqual(cues[1]["sound"], "door")
        cmd = wc.build_audio_ducking_command("ffmpeg", Path("v.wav"), Path("m.mp3"), Path("o.wav"))
        self.assertTrue(any("sidechaincompress" in c for c in cmd))

    def test_feature11_multi_node_chapter_dispatch(self):
        manifest = {"chapters": [{"index": i, "status": "pending"} for i in range(1, 7)]}
        nodes = [
            {"node_id": "colab", "vram_gb": 15, "healthy": True},
            {"node_id": "kaggle", "vram_gb": 30, "healthy": True},
            {"node_id": "down", "vram_gb": 30, "healthy": False},
        ]
        plan = wc.assign_chapters_to_nodes(manifest, nodes)
        assigned = {p["node_id"]: p["chapters"] for p in plan}
        self.assertNotIn("down", assigned)
        self.assertEqual(len(assigned["kaggle"]), 4)
        self.assertEqual(len(assigned["colab"]), 2)
        with self.assertRaises(ValueError):
            wc.assign_chapters_to_nodes(manifest, [{"node_id": "x", "healthy": False}])

    def test_feature12_frame_qa_inspector(self):
        from PIL import Image, ImageDraw
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            black = d / "black.png"
            Image.new("RGB", (1280, 720), (0, 0, 0)).save(black)
            self.assertIn("black_frame", wc.inspect_frame_qa(black)["issues"])
            wrong = d / "wrong.png"
            Image.new("RGB", (640, 360), (50, 100, 150)).save(wrong)
            self.assertTrue(any("resolution_mismatch" in i for i in wc.inspect_frame_qa(wrong)["issues"]))
            good = d / "good.png"
            im = Image.new("RGB", (1280, 720), (20, 40, 80))
            dr = ImageDraw.Draw(im)
            dr.rectangle([(200, 100), (1000, 650)], fill=(240, 180, 60))
            im.save(good)
            self.assertTrue(wc.inspect_frame_qa(good)["ok"])

    def test_feature13_series_bible_and_assembly(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            with self.assertRaises(ValueError):
                wc.save_series_bible(d, {"intro_relpath": "../bad.mp4"})
            bible = wc.save_series_bible(d, {"channel_name": "WhatIfAR", "intro_relpath": "brand/intro.mp4"})
            self.assertEqual(wc.load_series_bible(d)["channel_name"], bible["channel_name"])
            cmd, lf = wc.build_series_assembly_command("ffmpeg", d / "i.mp4", d / "m.mp4", d / "o.mp4", d / "out.mp4")
            self.assertTrue(lf.is_file())
            self.assertIn("copy", cmd)

    def test_feature14_lossless_dub_mux(self):
        cmd = wc.build_dub_mux_command("ffmpeg", Path("v.mp4"), Path("en.wav"), Path("out_en.mp4"), Path("en.srt"), lang="en")
        self.assertIn("copy", cmd)
        self.assertIn("language=en", cmd)
        self.assertIn("mov_text", cmd)

    def test_feature15_validate_glb_gltf_and_snippet(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            glb = d / "car.glb"
            glb.write_bytes(b"glTF" + (2).to_bytes(4, "little") + (12).to_bytes(4, "little"))
            self.assertTrue(wc.validate_glb_or_gltf(glb)["ok"])
            bad = d / "bad.glb"
            bad.write_bytes(b"NOPE12345678")
            with self.assertRaises(ValueError):
                wc.validate_glb_or_gltf(bad)
            gltf = d / "box.gltf"
            gltf.write_text('{"asset":{"version":"2.0"}}', encoding="utf-8")
            self.assertTrue(wc.validate_glb_or_gltf(gltf)["ok"])
            js = wc.render_gltf_loader_snippet("./models/car.glb", "my-car", (1, 0, 2), 1.5)
            self.assertIn("GLTFLoader", js)
            self.assertIn("load_my_car", js)

    def test_feature16_youtube_timestamps_rules(self):
        manifest = {
            "total_duration_sec": 3700.0,
            "chapters": [
                {"index": 1, "start_sec": 0.0},
                {"index": 2, "start_sec": 5.0},   # too close (<10s), must be skipped
                {"index": 3, "start_sec": 75.0},
                {"index": 4, "start_sec": 3605.0},
            ],
        }
        ts = wc.format_youtube_timestamps(manifest, ["البداية", "قصير", "الذروة", "النهاية"])
        lines = ts.splitlines()
        self.assertTrue(lines[0].startswith("00:00:00 "))
        self.assertNotIn("قصير", ts)
        self.assertIn("00:01:15 الذروة", lines)
        self.assertIn("01:00:05 النهاية", lines)

    def test_kit_status_when_missing(self):
        with tempfile.TemporaryDirectory() as td:
            status = wc.get_whatif_kit_status(Path(td) / "missing_kit")
            self.assertFalse(status["installed"])
            self.assertIn("not installed", status["message"].lower())

    def test_install_whatif_kit_zip_rejects_traversal_symlink_and_bomb(self):
        import zipfile
        import stat
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            dest = base / "kit"

            # Path traversal
            z_trav = base / "trav.zip"
            with zipfile.ZipFile(z_trav, "w") as zf:
                zf.writestr("../escape.txt", "nope")
            with self.assertRaises(ValueError):
                wc.install_whatif_kit_zip(z_trav, dest)

            # Absolute path
            z_abs = base / "abs.zip"
            with zipfile.ZipFile(z_abs, "w") as zf:
                zf.writestr("/tmp/abs.txt", "nope")
            with self.assertRaises(ValueError):
                wc.install_whatif_kit_zip(z_abs, dest)

            # Symlink member
            z_sym = base / "sym.zip"
            with zipfile.ZipFile(z_sym, "w") as zf:
                zi = zipfile.ZipInfo("link.txt")
                zi.create_system = 3
                zi.external_attr = (stat.S_IFLNK | 0o777) << 16
                zf.writestr(zi, "/etc/passwd")
            with self.assertRaises(ValueError):
                wc.install_whatif_kit_zip(z_sym, dest)

            # Too many files / bomb guard
            z_many = base / "many.zip"
            with zipfile.ZipFile(z_many, "w") as zf:
                for i in range(6):
                    zf.writestr(f"f{i}.txt", "x")
            with self.assertRaises(ValueError):
                wc.install_whatif_kit_zip(z_many, dest, max_files=3)

            # Uncompressed size limit
            z_big = base / "big.zip"
            with zipfile.ZipFile(z_big, "w") as zf:
                zf.writestr("big.txt", "A" * 2048)
            with self.assertRaises(ValueError):
                wc.install_whatif_kit_zip(z_big, dest, max_total_bytes=1024)

    def test_install_and_patch_whatif_kit_720p_27fps_gpu(self):
        import zipfile
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            z_ok = base / "kit.zip"
            with zipfile.ZipFile(z_ok, "w") as zf:
                zf.writestr("what-if-kit/tools/kit.py", "FPS = 30\nNAME = 'demo'\n")
                zf.writestr("what-if-kit/engine/core.js", "export const W = 1920, H = 1080, FPS = 30;\n")
                zf.writestr("what-if-kit/tools/render.py", "ENCODER = ['libx264', '-preset', 'medium']\n")
            dest = base / "installed"
            res = wc.install_whatif_kit_zip(z_ok, dest)
            self.assertEqual(res["files_extracted"], 3)
            self.assertTrue((dest / "tools/kit.py").is_file())

            patched = wc.patch_whatif_kit_config(dest, width=1280, height=720, fps=27, prefer_gpu=True)
            self.assertIn("tools/kit.py", patched["patched_files"])
            self.assertIn("engine/core.js", patched["patched_files"])
            self.assertIn("tools/render.py", patched["patched_files"])
            self.assertIn("FPS = 27", (dest / "tools/kit.py").read_text(encoding="utf-8"))
            self.assertIn("W = 1280, H = 720, FPS = 27", (dest / "engine/core.js").read_text(encoding="utf-8"))
            render_text = (dest / "tools/render.py").read_text(encoding="utf-8")
            self.assertIn("COLABDECK_GPU_CONFIG", render_text)
            self.assertIn("gl-egl", render_text)

            # Idempotent second patch
            patched2 = wc.patch_whatif_kit_config(dest, width=1280, height=720, fps=27, prefer_gpu=True)
            self.assertEqual(patched2["patched_files"], [])

            st = wc.get_whatif_kit_status(dest)
            self.assertTrue(st["installed"])
            self.assertEqual(st["width"], 1280)
            self.assertEqual(st["height"], 720)
            self.assertEqual(st["fps"], 27)
            self.assertTrue(st["gpu_configured"])

            with self.assertRaises(ValueError):
                wc.patch_whatif_kit_config(base / "no_such_dir")

    def test_render_pipeline_runs_resumes_and_auto_merges(self):
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            out_dir = base / "out"
            kit_dir = base / "kit"
            (kit_dir / "tools").mkdir(parents=True)
            (kit_dir / "tools" / "render.py").write_text("# stub\n", encoding="utf-8")

            shots = [{"start": 0.0, "end": 40.0}, {"start": 40.0, "end": 80.0}]
            manifest = wc.build_or_load_manifest(out_dir, "pipe", shots, 80.0, target_chapter_sec=40.0)
            # Pre-complete chapter 1 to verify resume skips it
            (out_dir / manifest["chapters"][0]["filename"]).write_bytes(b"ch1")
            wc.mark_chapter_status(out_dir, manifest, 1, "completed")

            ran = []

            def fake_runner(ch, out_path, _manifest, _kit):
                ran.append(int(ch["index"]))
                out_path.write_bytes(b"ch2")

            def fake_merger(o_dir, _manifest, master_audio, ffmpeg_bin):
                final = o_dir / _manifest["final_filename"]
                final.write_bytes(b"merged-mp4")
                return {"final_file": str(final), "size_bytes": final.stat().st_size, "chapters_merged": 2, "has_master_audio": False}

            res = wc.run_chapter_render_pipeline(
                out_dir=out_dir,
                manifest=manifest,
                kit_dir=kit_dir,
                chapter_runner=fake_runner,
                merger=fake_merger,
            )
            self.assertEqual(ran, [2])
            self.assertEqual(res["state"], "completed")
            self.assertTrue(res["ready"])
            st = wc.get_run_status(out_dir, "pipe")
            self.assertEqual(st["state"], "completed")
            self.assertTrue(st["ready"])
            self.assertEqual(st["completed_chapters"], 2)

    def test_render_pipeline_records_failure_and_requires_kit(self):
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            out_dir = base / "out"
            shots = [{"start": 0.0, "end": 40.0}, {"start": 40.0, "end": 80.0}]
            manifest = wc.build_or_load_manifest(out_dir, "fail_pipe", shots, 80.0, target_chapter_sec=40.0)

            with self.assertRaises(ValueError):
                wc.run_chapter_render_pipeline(out_dir=out_dir, manifest=manifest, kit_dir=base / "missing_kit")

            kit_dir = base / "kit"
            (kit_dir / "tools").mkdir(parents=True)
            (kit_dir / "tools" / "render.py").write_text("# stub\n", encoding="utf-8")

            def failing_runner(ch, out_path, _m, _k):
                if int(ch["index"]) == 1:
                    out_path.write_bytes(b"ch1")
                    return
                raise RuntimeError("GPU OOM on chapter 2")

            with self.assertRaises(RuntimeError):
                wc.run_chapter_render_pipeline(out_dir=out_dir, manifest=manifest, kit_dir=kit_dir, chapter_runner=failing_runner)

            st = wc.get_run_status(out_dir, "fail_pipe")
            self.assertEqual(st["state"], "failed")
            self.assertEqual(st["completed_chapters"], 1)
            self.assertIn("OOM", st.get("error", ""))


if __name__ == "__main__":
    unittest.main()
