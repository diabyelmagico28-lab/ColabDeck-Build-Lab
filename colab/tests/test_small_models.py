import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class SmallModels(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.enterContext(patch.object(a, "WORKSPACE_DIR", self.root))

    def put(self, name, code):
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(code)
        return p

    def test_benchmark(self):
        self.assertGreaterEqual(len(a._BENCH_CASES), 6)
        def fake(model, messages, **kw):
            kw["usage"]["total"] = 7
            return "run_command" if len(messages)==2 else json.dumps({"source": next(
                good for _, _, broken, good in a._BENCH_CASES if broken in messages[1]["content"])})
        with patch.object(a, "_agent_llm_call", side_effect=fake):
            result = a._benchmark("tiny", 2)
        self.assertEqual(result["passed"], len(a._BENCH_CASES))
        self.assertEqual(result["tokens"], 14 * len(a._BENCH_CASES))
        self.assertEqual(result["first_pass"], 0)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_retrieval(self):
        self.put("logic.py","def checkout_payment():\n    return 'hidden-value'")
        self.put("View.swift","struct Checkout {}")
        self.put("build/Generated.kt","fun checkoutPayment() {}")
        out = a._mobile_snippets(self.root,"checkout payment")
        self.assertIn("logic.py",out)
        self.assertNotIn("hidden-value",out)
        self.assertNotIn("Generated",out)

    def test_contracts(self):
        self.put("api.py","class User(BaseModel):\n    age: int\n    name: str")
        for name, code in [("User.swift","struct User: Codable {\n let age: String\n let name: String\n}"),("User.kt","data class User(val age: String, val name: String)"),("user.dart","class User { final String age; final String name; }")]:
            self.put(name,code)
        report=a._verify_app_project()
        self.assertEqual(sum("User.age" in w for w in report["warnings"]),3)

    def test_architecture(self):
        self.put("Views/AuthView.swift","struct AuthView {}")
        self.put("Models/User.swift","struct User {}")
        self.put("delivery/ViewModels/Login.swift","struct Login {}")
        self.assertIn("MVVM", a._architecture(self.root))
        self.assertFalse((self.root/"architecture.json").exists())
        (self.root/"delivery/ViewModels/Login.swift").unlink()
        self.assertNotIn("MVVM",a._architecture(self.root))

    def test_graph(self):
        self.put("Api.swift","enum Api { static func load() {} }")
        self.put("Repo.swift","struct Repo { func get(){ Api.load() } }")
        self.put("View.swift","let repo = Repo()")
        self.put("Ignored.swift","// Repo()")
        graph=a._mobile_graph(self.root)
        self.assertEqual(a._impact(graph, {"Api.swift"}),{"Api.swift","Repo.swift","View.swift"})

    def test_generated_tests(self):
        for platform, suffix in zip(("ios_ipa","android_apk","flutter"),(".swift",".kt",".dart")):
            for feature in a._APP_BUILDING_BLOCKS[platform]:
                code = a._feature_test(platform,feature)
                self.assertIn("test", code.lower())
                self.assertIsNone(a._mobile_syntax_error(suffix,code),code)
        result = a._install_app_building_block(dict(platform="ios_ipa",feature="auth",path="Auth.swift"))
        self.assertIn("XCTest",result)

    def test_review(self):
        req=a.AgentRunRequest(goal="fix login",model="local",mode="single",self_review=True)
        history=[dict(role="user",content="Tool result (patch_file):\n- old\n+ new")]
        with patch.object(a,"_agent_inference",return_value='{"accepted":false,"reason":"missing validation"}') as ask:
            self.assertFalse(a._self_review("trial",req,history,"done"))
            self.assertIn("missing validation",history[-1]["content"])
            self.assertNotIn("tools",ask.call_args.kwargs)
        with patch.object(a,"_agent_inference",return_value='{"accepted":true}'):
            self.assertTrue(a._self_review("trial",req,history,"done"))
    def test_compress(self):
        messages=[dict(role="system",content="rules"),dict(role="user",content="goal")]
        messages += [dict(role="user",content="old"*1000) for _ in range(10)]
        messages.append(dict(role="user",content="Static check FAILED: fix User.swift"))
        result=a._compact_local(messages,2000)
        self.assertLessEqual(sum(len(m["content"]) for m in result),2000)
        self.assertEqual(result[:2],messages[:2])
        self.assertEqual(result[-1],messages[-1])
        self.assertEqual(len(messages),13)

    def test_sdk(self):
        text = a._sdk_context("SwiftUI search",None)
        self.assertIn("searchable",text)
        self.assertNotIn("Composable",text)
        self.assertIn("remember",a._sdk_context("Android settings",None))
        self.assertIn("dispose",a._sdk_context("Flutter login",None))
        self.assertEqual(a._sdk_context("write poem",None),"")

    def test_router(self):
        with patch.object(a,"_resident_models",return_value=["qwen2.5-coder:7b","llama3.2:3b"]):
            self.assertEqual(a._choose_local("auto-local","repair Flutter app"),"qwen2.5-coder:7b")
            self.assertEqual(a._choose_local("llama3.2:3b","fix Swift"),"llama3.2:3b")
        with patch.object(a,"_resident_models",return_value=[]), self.assertRaises(a.HTTPException):
            a._choose_local("auto-local","fix Swift")

    def test_incremental(self):
        self.put("Api.swift","enum Api { static func renamed() {} }")
        self.put("Screen.swift","let result = Api.load()")
        self.put("Other.swift","struct Broken {")
        pending={"check:Api.swift"}
        history=[]
        self.assertFalse(a._verification_gate(pending,history))
        self.assertIn("Api.load",str(history))
        self.assertNotIn("Other.swift",str(history))
        self.put("Screen.swift","let result = Api.renamed()")
        self.assertTrue(a._verification_gate(pending,history))

    def test_fingerprint(self):
        first = a._error_fingerprint("One.swift:10: SwiftUI symbols require import SwiftUI.")
        other = a._error_fingerprint("Two.swift:70: SwiftUI symbols require import SwiftUI.")
        self.assertEqual(first,other)
        self.assertNotIn("One",first)
        self.assertNotEqual(first,a._error_fingerprint("Two.swift:70: URLSession requires explicit import Foundation."))
        self.put("app_lessons.json",json.dumps({"ios":["swiftui_import"]}))
        out=a._after_mobile_edit(self.root/"A.swift","struct A: View {}")
        self.assertIn("Previous repair",out)
        self.assertNotIn("Previous repair",a._after_mobile_edit(self.root/"A.swift","let x = URLSession.shared"))

    def test_benchmark_route_guards(self):
        route=next(r for r in a.app.routes if r.path=="/api/app/benchmark")
        self.assertIn(a.verify_token,[d.call for d in route.dependant.dependencies])
        with patch.object(a,"_resident_models",return_value=[]), patch.object(a,"_agent_llm_call") as llm:
            with self.assertRaises(a.HTTPException):
                a.mobile_benchmark(a.MobileBenchmarkRequest(model="missing"))
            llm.assert_not_called()

    def test_benchmark_rejects_joined_code(self):
        source=a._BENCH_CASES[0][-1].replace("import SwiftUI","import\nSwiftUI")
        with patch.object(a,"_agent_llm_call",return_value=json.dumps({"source":source})):
            result=a._benchmark("local",1)
        self.assertFalse(result["cases"][0]["passed"])

    def test_review_sees_written_code(self):
        self.put("App.swift","struct Demo {}")
        req=a.AgentRunRequest(goal="fix Swift", model="local",mode="single",self_review=True)
        history=[dict(role="assistant",content=json.dumps(dict(tool="write_file",args=dict(path="App.swift",content="struct Demo {}")))),
                 dict(role="user",content="Tool result (write_file):\nWrote 14 chars to App.swift\nStatic check passed")]
        with patch.object(a, "_agent_inference",return_value='{"accepted":true}') as ask:
            a._self_review("run",req,history,"done")
        self.assertIn("struct Demo",str(ask.call_args))

    def test_feature_separation(self):
        self.assertNotIn("XCTest",a._developer_feature("ios","auth"))

    def test_two_message_budget(self):
        messages=[dict(role="system",content="policy"),dict(role="user",content="Goal"+"x"*3000+"evidence")]
        out=a._compact_local(messages,1000)
        self.assertLessEqual(sum(len(m["content"]) for m in out),1000)
        self.assertTrue(out[-1]["content"].endswith("evidence"))

    def test_invalid_inventory(self):
        with patch.object(a,"ollama_request_json",return_value={"models":None}):
            for action in (lambda:a._choose_local("auto-local","ios"),
                           lambda:a.mobile_benchmark(a.MobileBenchmarkRequest(model="local"))):
                with self.assertRaises(a.HTTPException) as ctx:
                    action()
                self.assertEqual(ctx.exception.status_code,503)

    def test_benchmark_rejects_tool_envelope(self):
        with patch.object(a,"_agent_llm_call",return_value=json.dumps(
                {"source":a._BENCH_CASES[0][-1],"tool":"write_file"})):
            self.assertEqual(a._benchmark("local",1)["passed"],0)

    def test_review_keeps_latest_failure(self):
        req=a.AgentRunRequest(goal="ios",model="local",mode="single",self_review=True)
        history=[dict(role="assistant",content=json.dumps({"tool":"write_file","args":{"content":"struct A {}"}})),
                 dict(role="user",content="Tool result (write_file):\nWrote 11 chars to A.swift")]*5
        history.append(dict(role="user",content="Tool result (verify_app_project):\nFAILED_LATEST"))
        with patch.object(a,"_agent_inference",return_value='{"accepted":false}') as ask:
            a._self_review("run",req,history,"done")
            self.assertIn("FAILED_LATEST",str(ask.call_args))

    def test_arabic_auto_route(self):
        with patch.object(a,"_resident_models",return_value=["qwen2.5-coder:7b","llama3.2:3b"]):
            self.assertEqual(a._choose_local("auto-local","إصلاح واجهة آيفون"),"qwen2.5-coder:7b")

    def test_dart_dependencies(self):
        self.put("lib/calc.dart","int total(int n) => n + 1;")
        self.put("lib/screen.dart","import 'calc.dart';\nint shown() => total(3);")
        self.put("lib/export.dart","export 'calc.dart';")
        self.put("lib/top.dart","int readValue() => shown();")
        graph=a._mobile_graph(self.root)
        self.assertEqual(a._impact(graph,{"lib/calc.dart"}),{"lib/calc.dart","lib/screen.dart","lib/export.dart","lib/top.dart"})

    def test_incremental_dart_import(self):
        self.put("calc.dart","int total() => 2;")
        self.put("card.dart","import 'calc.dart';\nimport 'absent.dart';")
        self.assertFalse(a._verification_gate({"check:calc.dart"},[]))

    def test_rag_incomplete_string(self):
        self.put("Screen.swift",'struct Checkout {}\nlet key = "private-fragment')
        self.assertNotIn("private-fragment",a._mobile_snippets(self.root,"checkout"))

    def test_architecture_drift(self):
        self.put("Models/User.swift","struct User {}")
        old=a._architecture(self.root)
        self.put("Views/X.swift","struct X {}")
        change=a._architecture(self.root,old)
        self.assertIn("Prior layout",change)
        self.assertNotIn("Prior layout",a._architecture(self.root,change))

    def test_contract_nested_constructor(self):
        self.put("api.py","class User(BaseModel):\n    age: int")
        self.put("user.dart","class User { const User({required this.age}); final String age; }")
        self.assertTrue(any("User.age" in w for w in a._contract_warnings(self.root)))

    def test_sdk_prioritizes_arabic(self):
        self.assertIn("URLSession",a._sdk_context("سويفت اتصال بالشبكة",None))

    def test_unrelated_filename_not_a_brace_failure(self):
        issue = "lib/main.dart:2: Missing local Dart source: Unclosed.dart"
        self.assertEqual(a._error_fingerprint(issue),"unknown")
        self.assertEqual(a._error_fingerprint("Main.kt: Unclosed '{' opened at line 5"),"brace_balance")

    def test_generated_package_imports(self):
        self.put("demo/pubspec.yaml","name: demo_app\ndependencies:\n  flutter:\n    sdk: flutter")
        out=a._install_app_building_block(dict(platform="flutter",feature="auth",path="demo/lib/screens/login.dart"))
        self.assertIn("package:demo_app/screens/login.dart",out)
        out=a._install_app_building_block(dict(platform="android_apk",feature="settings",path="demo/Settings.kt",package="org.demo.settings"))
        self.assertIn("package org.demo.settings",out)

    def test_benchmark_does_not_displace_video(self):
        with patch.object(a.STATE,"video_pipe",object()), patch.object(a,"_resident_models",return_value=["tiny"]), \
                patch.object(a,"_benchmark") as run:
            with self.assertRaises(a.HTTPException) as ctx:
                a.mobile_benchmark(a.MobileBenchmarkRequest(model="tiny"))
            self.assertEqual(ctx.exception.status_code,409)
            run.assert_not_called()

    def test_graph_preserves_project_isolation(self):
        with tempfile.TemporaryDirectory() as temp:
            other=Path(temp)/"X.swift"
            other.write_text("struct HiddenData {}")
            (self.root/"Alias.swift").symlink_to(other)
            self.assertNotIn("Alias.swift",a._mobile_graph(self.root))
            self.assertEqual(a._mobile_snippets(self.root,"HiddenData"),"")
