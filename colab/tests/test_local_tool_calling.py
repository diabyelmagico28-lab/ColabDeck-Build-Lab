import io
import json
import sys
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a  # noqa: E402


class LocalToolCallingTests(unittest.TestCase):
    def test_build_ollama_tools_filters_unknown_and_builds_schemas(self):
        tools = a._build_ollama_tools(["read_file", "patch_file", "does_not_exist"])
        names = [t["function"]["name"] for t in tools]
        self.assertEqual(names, ["read_file", "patch_file"])
        for t in tools:
            self.assertEqual(t["type"], "function")
            fn = t["function"]
            self.assertIn("description", fn)
            self.assertEqual(fn["parameters"]["type"], "object")
            self.assertIsInstance(fn["parameters"]["properties"], dict)

    def test_model_supports_tools_catalog_lookup(self):
        self.assertTrue(a._model_supports_tools("qwen2.5-coder:7b"))
        self.assertTrue(a._model_supports_tools("llama3.2:3b"))
        self.assertFalse(a._model_supports_tools("deepseek-r1:8b"))
        self.assertFalse(a._model_supports_tools("gemma3:4b"))
        # Unknown model defaults to False (safe markdown JSON fallback)
        self.assertFalse(a._model_supports_tools("unknown-custom-model:latest"))

    def test_agent_llm_call_sends_tools_and_parses_dict_and_string_args(self):
        seen_payloads = []

        def fake_ollama(path, method="GET", payload=None, timeout=180.0):
            seen_payloads.append(payload)
            if len(seen_payloads) == 1:
                return {
                    "message": {
                        "tool_calls": [
                            {"function": {"name": "read_file", "arguments": {"path": "main.py"}}}
                        ]
                    },
                    "prompt_eval_count": 10,
                    "eval_count": 5,
                }
            return {
                "message": {
                    "tool_calls": [
                        {"function": {"name": "patch_file", "arguments": '{"path":"main.py","old_text":"a","new_text":"b"}'}}
                    ]
                }
            }

        with mock.patch.object(a, "_unload_video_if_loaded"), \
             mock.patch.object(a, "ollama_request_json", side_effect=fake_ollama):
            usage = {}
            out1 = a._agent_llm_call(
                "qwen2.5-coder:7b",
                [{"role": "user", "content": "read"}],
                usage=usage,
                tools=["read_file", "patch_file"],
            )
            out2 = a._agent_llm_call(
                "qwen2.5-coder:7b",
                [{"role": "user", "content": "patch"}],
                tools=["read_file", "patch_file"],
            )

        self.assertEqual(usage.get("total"), 15)
        self.assertIn("tools", seen_payloads[0])
        self.assertEqual([t["function"]["name"] for t in seen_payloads[0]["tools"]], ["read_file", "patch_file"])
        self.assertEqual(json.loads(out1), {"tool": "read_file", "args": {"path": "main.py"}})
        self.assertEqual(json.loads(out2), {"tool": "patch_file", "args": {"path": "main.py", "old_text": "a", "new_text": "b"}})

    def test_agent_llm_call_skips_tools_for_non_tool_model(self):
        seen_payloads = []

        def fake_ollama(path, method="GET", payload=None, timeout=180.0):
            seen_payloads.append(payload)
            return {"message": {"content": "done"}}

        with mock.patch.object(a, "_unload_video_if_loaded"), \
             mock.patch.object(a, "ollama_request_json", side_effect=fake_ollama):
            out = a._agent_llm_call(
                "deepseek-r1:8b",
                [{"role": "user", "content": "hi"}],
                tools=["read_file"],
            )

        self.assertEqual(out, "done")
        self.assertNotIn("tools", seen_payloads[0])

    def test_agent_llm_call_falls_back_on_http_400_tools_unsupported(self):
        seen_payloads = []

        def fake_ollama(path, method="GET", payload=None, timeout=180.0):
            seen_payloads.append(dict(payload))
            if "tools" in payload:
                body = io.BytesIO(b'{"error":"model does not support tools"}')
                raise urllib.error.HTTPError("http://127.0.0.1:11434/api/chat", 400, "Bad Request", {}, body)
            return {"message": {"content": '```json\n{"tool":"list_files","args":{}}\n```'}}

        with mock.patch.object(a, "_unload_video_if_loaded"), \
             mock.patch.object(a, "ollama_request_json", side_effect=fake_ollama):
            out = a._agent_llm_call(
                "qwen2.5-coder:7b",
                [{"role": "user", "content": "list"}],
                tools=["list_files"],
            )

        self.assertEqual(len(seen_payloads), 2)
        self.assertIn("tools", seen_payloads[0])
        self.assertNotIn("tools", seen_payloads[1])
        self.assertEqual(a._extract_tool_call(out), ("list_files", {}))


if __name__ == "__main__":
    unittest.main()
