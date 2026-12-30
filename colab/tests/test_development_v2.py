"""Offline development workflow tests. No build or model downloads."""
import json
from pathlib import Path
import sys
import unittest
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import agent_core as core


class DevelopmentTests(unittest.TestCase):
    def test_graph_and_roles(self):
        plan = core.plan_tasks([{"title":"UI","agent":"ios","depends_on":[2]},
                                {"title":"API","agent":"backend","depends_on":[]}])
        self.assertEqual(core.ready_task(plan)["assigned_agent"], "backend")
        plan[1]["status"]="done"
        self.assertEqual(core.ready_task(plan)["assigned_agent"], "ios")
        for bad in [[{"title":"cyclic","depends_on":[1]}],
                    [{"title":"bad","depends_on":[3]}],
                    [{"title":"no","agent":"publisher"}]]:
            with self.assertRaises(core.Halt):
                core.plan_tasks(bad)
        self.assertEqual(core.plan_tasks(["one","two"])[1]["dependencies"],[1])

    def test_diagnostics(self):
        text = ("warning: unrelated\n/Users/runner/work/Deck/ios/A.swift:23:8: error: missing type\n"
                "ios/A.swift:23:8: error: missing type\n::error file=colab/helper.py,line=6,col=3::invalid syntax\n"
                "error: process completed with exit code 65")
        result = core.diagnostics(text)
        self.assertEqual([(x["path"],x["line"]) for x in result],[("ios/A.swift",23),("colab/helper.py",6)])
        self.assertEqual(core.diagnostics("warning: noise"),[])
        self.assertNotIn("private-value",str(core.diagnostics("ios/A.swift:23:8: error: token=private-value")))

    def test_recall_and_compaction(self):
        state={"tasks":[{"title":"API","status":"done","summary":"Keep old endpoint","files":["app.py"]}],
               "notes":["remember"],"errors":["old"],"history":[]}
        # The expanded memory keeps 128 deduplicated records, not the legacy 16.
        # Exercise eviction beyond the new limit instead of just relaxing the assertion.
        for n in range(140):
            core.remember(state, "read_file", {"path":"app.py"}, None, str(n))
        self.assertEqual(len(state["memory"]), 128)
        self.assertEqual(state["memory"][0]["result"], "12")
        self.assertEqual(state["memory"][-1]["result"], "139")
        self.assertIn("Keep old endpoint",str(core.recall(state,"app.py")))
        self.assertNotIn("private-value", str(core.recall({"tasks":[],"notes":["token=private-value"]},"")))
        self.assertLessEqual(sum(len(x["content"]) for x in core.bounded(
            [{"role":"system","content":"rules"},{"role":"user","content":"z"*40000}], 8000)),8000)

    def test_real_catalog(self):
        items=json.loads((ROOT/"model_catalog.json").read_text())
        self.assertEqual(len(set(m["id"] for m in items)),58)
        self.assertEqual(len(items),58)
        self.assertEqual(next(m["repo_or_tag"] for m in items if m["id"]=="ltx-2.3"),"diffusers/LTX-2.3-Diffusers")
        self.assertTrue(all(m["size_gb"]>0 and m["min_vram_gb"]<=m["recommended_vram_gb"] for m in items))
        self.assertTrue(all(bool(m.get("license")) for m in items))
        self.assertTrue(all(isinstance(m.get("uncensored"), bool) for m in items))
        self.assertTrue(all(bool(m.get("quant_tags")) for m in items))
    def test_diagnostic_context_resolves_only_unique_sources(self):
        with tempfile.TemporaryDirectory() as name:
            root=Path(name)/"source"
            root.mkdir()
            (root/"test.swift").write_text("let name = 42\n")
            project=core.Project(root)
            report=core.diagnostics("test.swift:1:2: error: expected string")
            self.assertIn("let name = 42",str(core.diagnostic_context(project,report)))
            report[0]["path"]="../outside.swift"
            self.assertNotIn("let name = 42",str(core.diagnostic_context(project,report)))

    def test_workflow_repairs_and_recalls(self):
        from types import SimpleNamespace
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as name:
            root=Path(name)/"current"
            source=root/"source"
            source.mkdir(parents=True)
            (source/"app.py").write_text("value = 1 +\n")
            previous=Path(name)/"agent_0000000001"
            previous.mkdir()
            base=dict(branch="dev",sha="a"*40)
            (previous/"task.json").write_text(json.dumps(dict(
                review="retain numeric value", base=base, tasks=[], notes=[])))
            req=SimpleNamespace(goal="fix syntax",max_steps=10,github_token=None,
                                prior_run_id=previous.name,
                                build_log=json.dumps(core.diagnostics("app.py:1:12: error: syntax error")))
            responses=iter([dict(tasks=[dict(title="Fix syntax",agent="debugger")]),
                            dict(tool="read_file",args=dict(path="app.py")),
                            dict(tool="patch_file",args=dict(path="app.py",old_text="1 +",new_text="1",
                                 sha256=core.sha((source/"app.py").read_bytes()))),
                            dict(tool="task_done",args=dict(summary="Corrected invalid syntax")),
                            dict(accepted=True,summary="AST checked")])
            approvals=[]
            def approve(tool,args):
                approvals.append(tool)
                return True
            def ask(messages):
                self.assertIn("retain numeric value",messages[1]["content"])
                return json.dumps(next(responses))
            with patch.object(core,"discover",return_value=base),patch.object(core,"checkout",return_value=source):
                core.develop(root,req,None,ask,approve,lambda *a:None,lambda:False)
            self.assertIn("reuse_memory",approvals)
            self.assertIn("patch_file",approvals)
            self.assertEqual((source/"app.py").read_text(),"value = 1\n")
            self.assertNotIn("build",approvals)

    def test_parse_think_and_prose(self):
        self.assertEqual(core.parse('<think>plan first</think>\n```json\n{"tool":"git_log","args":{}}\n```')["tool"], "git_log")
        self.assertEqual(core.parse('Sure:\n{"tool":"verify_project","args":{}}')["tool"], "verify_project")
        with self.assertRaises(ValueError):
            core.parse('{"a":1} {"b":2}')
        with self.assertRaises(ValueError):
            core.parse('[1, 2, 3]')

    def test_repo_summary_dependents_and_ranked_search(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name) / "source"
            root.mkdir()
            (root / "helper.py").write_text("def compute_score(x):\n    return x * 2\n")
            (root / "api.py").write_text('from helper import compute_score\n@app.get("/score")\ndef get_score():\n    return compute_score(3)\n')
            (root / "AppView.swift").write_text("struct AppView {}\nextension AppView {\n    init() {}\n}\ntypealias Score = Int\n")
            (root / "util.ts").write_text("export const calcItem = (x: number) => x + 1\n")
            proj = core.Project(root)
            summary = json.loads(proj.tool("get_repo_summary", {}, lambda *a: True)["content"])
            self.assertEqual(summary["total_files"], 4)
            self.assertEqual(summary["endpoints_count"], 1)
            self.assertIn("AppView.swift", summary["swift_views"])
            deps = json.loads(proj.tool("get_dependencies", {"path": "helper.py"}, lambda *a: True)["content"])
            self.assertIn("api.py", deps["dependents"])
            swift_syms = proj.index("AppView.swift")["symbols"]
            self.assertTrue({"AppView", "init", "Score"} <= set(swift_syms))
            self.assertIn("calcItem", proj.index("util.ts")["symbols"])
            sym_hits = proj.tool("find_symbol", {"query": "compute_score"}, lambda *a: True)["content"]
            self.assertTrue(sym_hits.startswith("helper.py:1"))

    def test_snapshots_and_yaml_verify(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name) / "source"
            root.mkdir()
            f = root / "config.yaml"
            f.write_bytes(b"name: demo\r\n")
            proj = core.Project(root)
            with self.assertRaises(ValueError):
                proj.save("config.yaml", f.read_text(), "name: v1\n")
            before = f.read_bytes().decode("utf-8")
            proj.save("config.yaml", before, "name: v1\n")
            snap = proj.tool("save_snapshot", {"label": "good"}, lambda *a: True)
            sid = snap["snapshot_id"]
            self.assertEqual(len(proj.tool("list_snapshots", {}, lambda *a: True)["snapshots"]), 1)
            proj.save("config.yaml", "name: v1\n", "name:\tbad\n")
            with self.assertRaises(ValueError):
                proj.check()
            approvals = []
            res = proj.tool("restore_snapshot", {"snapshot_id": sid}, lambda t, a: approvals.append(t) or True)
            self.assertEqual(approvals, ["restore_snapshot"])
            self.assertEqual(res["restored"], ["config.yaml"])
            self.assertEqual(f.read_text(), "name: v1\n")
            self.assertEqual(proj.check()["config.yaml"], "YAML basic check")
