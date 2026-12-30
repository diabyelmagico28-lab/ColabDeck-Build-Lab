import XCTest
@testable import ColabDeck

final class ContractTests: XCTestCase {
    func testTrackingStopIsNotBuildCancellation() {
        XCTAssertTrue(ChatSupervisorRouter.stopsBuildTracking("وقف متابعة البناء"))
        XCTAssertTrue(ChatSupervisorRouter.stopsBuildTracking("أوقف متابعة الـBuild"))
        XCTAssertFalse(ChatSupervisorRouter.stopsBuildTracking("وقف البناء"))
        XCTAssertFalse(ChatSupervisorRouter.stopsBuildTracking("اشرح وقف متابعة البناء"))
        XCTAssertFalse(ChatSupervisorRouter.stopsBuildTracking("وقف متابعة البناء وارفع"))
    }

    func testACPActivity() throws {
        let acpFixture = #"{"replay":true,"messages":[{"method":"session/update","params":{"sessionId":"r","update":{"sessionUpdate":"tool_call","toolCallId":"s","title":"read","status":"completed"}}},{"method":"session/request_permission","params":{"sessionId":"r","toolCall":{"toolCallId":"a","title":"edit"},"options":[{"optionId":"reject","name":"Reject","kind":"reject_once"}]}}]}"#
        let feed = try JSONDecoder().decode(ACPActivity.self, from: Data(acpFixture.utf8))
        XCTAssertEqual(feed.messages.first?.params.update?.toolCallId, "s")
        XCTAssertEqual(feed.messages.last?.params.toolCall?.toolCallId, "a")
        let delta = ACPActivity(workspaceID: nil, cursor: "2", replay: false, messages: feed.messages)
        XCTAssertEqual(delta.merged(with: feed, pendingID: "a").messages.count, 2)
        XCTAssertEqual(delta.merged(with: feed, pendingID: nil).messages.count, 1)
    }

    @MainActor func testMissingWorkspaceNeverFallsBackToPrimary() {
        let session = SessionManager()
        let legacy = ColabAPIClient(baseURL: "https://example.invalid", token: "test")
        XCTAssertNil(session.ownerClient(UUID().uuidString, legacy: legacy))
        XCTAssertTrue(session.ownerClient(nil, legacy: legacy) === legacy)
    }

    func testTunnelProofAndOrigins() {
        XCTAssertEqual(ColabAPIClient.tunnelProof(nonce: String(repeating: "a", count: 32), token: "test-key-for-probe-only"),
                       "7f64baa1f839d0ead086a1f472fa3a0be142f8d78f56c8d1637e85e890334d75")
        XCTAssertTrue(ColabAPIClient.validTunnelOrigin("https://node.example:443"))
        for bad in ["http://node.example", "https://a@node.example", "https://host/path", "https://host?query", "https://node:65536"] {
            XCTAssertFalse(ColabAPIClient.validTunnelOrigin(bad))
        }
    }

    func testGeminiModelValidation() {
        XCTAssertTrue(GeminiClient.valid("gemini-2.5-flash"))
        XCTAssertTrue(GeminiClient.valid("gemini-2.5-pro-preview"))
        XCTAssertFalse(GeminiClient.valid(""))
        XCTAssertFalse(GeminiClient.valid("gpt-4o"))
        XCTAssertFalse(GeminiClient.valid("gemini-2.5-flash invalid"))
        XCTAssertFalse(GeminiClient.valid("gemini-../evil"))
    }

    func testDecodeWhatIfKitStatus() throws {
        let json = """
        {
          "installed": true,
          "width": 1280,
          "height": 720,
          "fps": 27,
          "gpu_configured": true,
          "files": ["tools/kit.py", "engine/core.js", "tools/render.py"],
          "message": "Ready.",
          "has_nvenc": false,
          "patched_files": ["tools/kit.py"]
        }
        """
        let decoded = try JSONDecoder().decode(WhatIfKitStatus.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.installed)
        XCTAssertEqual(decoded.width, 1280)
        XCTAssertEqual(decoded.height, 720)
        XCTAssertEqual(decoded.fps, 27)
        XCTAssertTrue(decoded.gpu_configured)
        XCTAssertEqual(decoded.files.count, 3)
    }

    func testDecodeWhatIf3DVersionBothIntAndString() throws {
        let glb = """
        {"ok": true, "format": "glb", "version": 2, "size_bytes": 1024, "loader_snippet": "import { GLTFLoader }"}
        """
        let gltf = """
        {"ok": true, "format": "gltf", "version": "2.0", "size_bytes": 512}
        """
        let decodedGLB = try JSONDecoder().decode(WhatIf3DValidationResult.self, from: Data(glb.utf8))
        let decodedGLTF = try JSONDecoder().decode(WhatIf3DValidationResult.self, from: Data(gltf.utf8))
        XCTAssertEqual(decodedGLB.version, "2")
        XCTAssertEqual(decodedGLTF.version, "2.0")
    }

    func testDecodeAppIconAndLocalVisionResults() throws {
        let iconJSON = """
        {"subdir": "demo", "accent_color": "#06B6D4", "files_written": ["demo/assets/icon.png"], "icon_b64": "AAAA", "summary": "ok"}
        """
        let icon = try JSONDecoder().decode(AppIconResult.self, from: Data(iconJSON.utf8))
        XCTAssertEqual(icon.subdir, "demo")
        XCTAssertEqual(icon.files_written.count, 1)

        let visionJSON = """
        {
          "model": "llava:7b",
          "design": {
            "title": "Demo",
            "subtitle": "Sub",
            "background": "#0F172A",
            "accent": "#06B6D4",
            "foreground": "#FFFFFF",
            "items": ["Card 1"],
            "layout": "list"
          }
        }
        """
        let vision = try JSONDecoder().decode(LocalScreenshotAnalyzeResult.self, from: Data(visionJSON.utf8))
        XCTAssertEqual(vision.model, "llava:7b")
        XCTAssertEqual(vision.design.layout, "list")
    }

    func testDecodeWhatIfAutoRunWithShots() throws {
        let json = """
        {
          "status": {
            "film_name": "story",
            "state": "planned",
            "total_duration_sec": 30.0,
            "total_shots": 1,
            "total_chapters": 1,
            "completed_chapters": 0,
            "download_path": "/api/whatif/download/story"
          },
          "manifest": {
            "film_name": "story",
            "width": 1280,
            "height": 720,
            "fps": 27,
            "total_duration_sec": 30.0,
            "target_chapter_sec": 75.0,
            "voice_profile": "ar_male_narrator",
            "prefer_gpu": true,
            "final_filename": "final_video.mp4",
            "chapters": [
              {
                "index": 1,
                "filename": "chapter_01.mp4",
                "first_shot_idx": 0,
                "last_shot_idx": 0,
                "start_sec": 0.0,
                "end_sec": 30.0,
                "start_frame": 0,
                "end_frame": 810,
                "duration_sec": 30.0,
                "status": "pending"
              }
            ]
          },
          "shots": [{"index": 1, "start": 0.0, "end": 30.0, "text": "مرحبا"}],
          "has_nvenc": true
        }
        """
        let run = try JSONDecoder().decode(WhatIfAutoRunResult.self, from: Data(json.utf8))
        XCTAssertEqual(run.shots?.count, 1)
        XCTAssertEqual(run.manifest.fps, 27)
        XCTAssertEqual(run.has_nvenc, true)
    }
}
