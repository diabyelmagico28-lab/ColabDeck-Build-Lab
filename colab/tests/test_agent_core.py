"""Offline acceptance tests. No model, network, repository publishing or app builds."""
import base64
import json
from pathlib import Path
import re
import sys
import tempfile
import unittest
import zlib
from types import SimpleNamespace
from unittest.mock import patch, Mock

BASE=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(BASE))
import agent_core as core


class CoreTests(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d=Path(tmp.name)
        self.root=self.d/"source"
        self.root.mkdir()
        self.f=self.root/"app.py"
        self.f.write_text('from helpers import add\n@app.get("/sum")\ndef total():\n    return add(1,2)\n')
        (self.root/"helpers.py").write_text("def add(a,b):\n    return a-b\n")
        self.project=core.Project(self.root)
        self.req=SimpleNamespace(goal="fix addition",max_steps=40,github_token="fake")
        self.base=dict(branch="dev",sha="f"*40,date="2026")
        self.ok=lambda *a:True

    def test_shared_execution_budget(self):
        req = SimpleNamespace(max_steps=40, auto_continue_batches=1, time_budget_seconds=60)
        self.assertEqual(core.execution_step_budget(req), 80)
        with patch.object(core.time, "monotonic", side_effect=[100, 100, 160]):
            budget = core.ExecutionBudget(req)
            budget.take()
            self.assertEqual(budget.used, 1)
            self.assertFalse(budget.available())
        budget = core.ExecutionBudget(SimpleNamespace(max_steps=1))
        budget.take()
        with self.assertRaises(core.Halt):
            budget.take()

    def test_develop_auto_batches_and_resume(self):
        self.req.max_steps = 1
        self.req.auto_continue_batches = 1
        script = iter([dict(tasks=["Inspect"]),
                       dict(tool="read_file", args=dict(path="app.py")),
                       dict(tool="get_file_outline", args=dict(path="app.py"))])
        with self.assertRaises(core.Halt):
            self.run_script(script)
        state = json.loads((self.d/"task.json").read_text())
        self.assertEqual(state["turn"], 2)
        self.assertEqual(state["tasks"][0]["status"], "running")
        self.assertEqual(state["read"]["app.py"], core.sha(self.f.read_bytes()))

    def test_cursor_utf8_outline_and_references(self):
        raw=("نص طويل جدًا.\n"*32000+"THE_END").encode()
        (self.root/"big.txt").write_bytes(raw)
        chunks=[]
        offset=0
        while True:
            r=self.project.tool("read_file_chunk",dict(path="big.txt",offset=offset),self.ok)
            self.assertEqual(r["total_lines"],32001)
            self.assertEqual(r["total_bytes"],len(raw))
            chunks.append(r["content"].encode())
            if r["complete"]:
                break
            offset=r["next_offset"]
        self.assertEqual(b"".join(chunks),raw)
        self.assertIn("THE_END",self.project.tool("search_in_project",{"query":"THE_END"},self.ok)["content"])
        info=self.project.index("app.py")
        self.assertIn("helpers",info["imports"])
        self.assertIn("total",info["symbols"])
        self.assertEqual(info["endpoints"],[["get","/sum",3]])
        self.assertIn("helpers.py",self.project.tool("find_references",dict(query="add"),self.ok)["content"])

    def test_conflict_and_undo(self):
        args=dict(path="app.py",old_text="total",new_text="total2",sha256=core.sha(self.f.read_bytes()))
        before=self.f.read_bytes()
        self.project.tool("patch_file",args,self.ok)
        self.assertIn("total2",self.project.index("app.py")["symbols"])
        with self.assertRaises(ValueError):
            self.project.tool("patch_file",args,self.ok)
        self.assertIn("+def total2",self.project.diff())
        core.Project(self.root).tool("undo",{},self.ok)
        self.assertEqual(self.f.read_bytes(),before)
        self.assertEqual(core.Project(self.root).diff(),"")
        def race(*a):
            self.f.write_text("external")
        with self.assertRaises(ValueError):
            self.project.tool("patch_file",args,race)
        self.assertEqual(self.f.read_text(),"external")

    def test_restrict(self):
        alias = self.root / "alias.py"
        alias.write_bytes(self.f.read_bytes())
        original = Path.is_symlink
        with patch.object(Path, "is_symlink", lambda item: item == alias or original(item)):
            with self.assertRaisesRegex(ValueError, "Symlink excluded"):
                self.project.path("alias.py", True)
        for name in ("../app.py",".git/config",".github/workflows/a.yml","/tmp/file.py"):
            with self.assertRaises(ValueError):
                self.project.path(name,True)
        for op in ("run_command","git_push","trigger_workflow","github_api"):
            with self.assertRaises(ValueError):
                self.project.tool(op,{},self.ok)

    def test_restrict_real_symlink(self):
        try:
            (self.root / "alias.py").symlink_to(self.f)
        except OSError as exc:
            if getattr(exc, "winerror", None) == 1314:
                self.skipTest("Windows does not grant real symlink creation")
            raise
        with self.assertRaisesRegex(ValueError, "Symlink excluded"):
            self.project.path("alias.py", True)

    def test_parse_model_json_and_malformed_delimiters(self):
        expected = {"tool": "read_file", "args": {"path": "app.py"}}
        payload = json.dumps(expected)
        for reply in (payload, "<THINK>ignore {junk}</THINK>" + payload,
                      "answer:\n```json\n" + payload + "\n```\ncomment",
                      "<think>outer <think>inner</think>" + payload,
                      "```json\n" + payload, "<think>" + payload,
                      "```json\n" + payload + "\n```\ntrailing {comment}"):
            with self.subTest(reply=reply):
                self.assertEqual(core.parse(reply), expected)
        for reply in ("<think>" * 20000, "```json {" * 20000,
                      " " * 20000 + "not JSON", payload + payload):
            with self.assertRaises(ValueError):
                core.parse(reply)

    def run_script(self,script,approval=None):
        def responder(messages):
            self.assertEqual(messages[0]["role"],"system")
            return json.dumps(next(script))
        with patch.object(core,"discover",return_value=self.base),patch.object(core,"checkout",return_value=self.root):
            return core.develop(self.d,self.req,None,responder,approval or self.ok,lambda *a:None,lambda:False)

    def test_resume_multifile_review(self):
        def call(tool,**args):
            return dict(tool=tool,args=args)
        steps=[dict(tasks=["Inspect","Fix","Test coverage"])]
        for n in range(12):
            steps.append(call("get_file_outline",path="helpers.py" if n%2 else "app.py"))
        steps+=[call("task_done",summary="Checked symbols")]
        for path,old,new in [("helpers.py","a-b","a+b"),("app.py","total","total_sum")]:
            steps.extend([call("read_file",path=path),call("patch_file",path=path,sha256=core.sha((self.root/path).read_bytes()),old_text=old,new_text=new)])
        steps.extend([call("task_done",summary="Fixed"),call("create_file",path="test_sum.py",content="from helpers import add\nassert add(2,1)==3\n"),
                      call("review_patch"),call("verify_project"),call("task_done",summary="Regression added"),
                      dict(accepted=True,summary="Diff reviewed")])
        script=iter(steps)
        self.req.max_steps=15
        with self.assertRaises(core.Halt):
            self.run_script(script)
        self.assertEqual(json.loads((self.d/"task.json").read_text())["turn"],15)
        self.assertIn("a+b",(self.root/"helpers.py").read_text())
        self.assertIn("Diff reviewed",self.run_script(script))
        result=core.build_preview(self.d,"agent_1234567890")
        self.assertEqual(len(result["files"]),3)
        self.assertTrue((self.d/"ColabDeck.patch").is_file())
        self.f.write_text("external change")
        with self.assertRaises(ValueError):
            core.build_preview(self.d,"agent_1234567890")

    def test_reject_and_no_progress(self):
        with self.assertRaises(core.Halt):
            self.run_script(iter([dict(tasks=["test"])]),lambda tool,args:tool!="approve_plan")
        self.assertFalse((self.d/"changes.json").exists())
        with self.assertRaises(core.Halt):
            self.run_script(iter([dict(tasks=["test"])]+[dict(tool="get_project_map")]*3))
        self.assertFalse((self.d/"ColabDeck.patch").exists())

    def test_branch_discovery(self):
        heads=[dict(name=n,commit={"sha":str(i)*40}) for i,n in enumerate(["main","dev","backup/a"])]
        def api(method,path,token):
            self.assertEqual(method,"GET")
            if "branches?" in path:
                return 200,heads
            return 200,{"committer":{"date":"2026-01-0"+str(int(path[-1])+1)}}
        self.assertEqual(core.discover(api,None)["branch"],"dev")

    def test_publication_requires_unchanged_base_and_new_ref(self):
        preview=dict(source="dev",branch="build/agent-1234567890",base="a"*40,digest="f"*64,changes={"app.py":("old","new")})
        api=Mock(return_value=(200,{"object":{"sha":"different"}}))
        with self.assertRaises(ValueError):
            core.publish(preview,"fake",api)
        api.assert_called_once()
        # In-memory API stub, never performs Git operations.
        api=Mock(side_effect=[(200,{"object":{"sha":preview["base"]}}),(200,{"tree":{"sha":"old"}}),
            (201,{"sha":"blob"}),(201,{"sha":"new"}),(201,{"sha":"commit"}),
            (201,{"object":{"sha":"commit"},"ref":"refs/heads/"+preview["branch"]})])
        self.assertEqual(core.publish(preview,"fake",api)["commit"],"commit")
        self.assertEqual(api.call_args.args[3]["ref"],"refs/heads/build/agent-1234567890")

    def test_notebook_sync(self):
        import shutil
        (self.root/"colab").mkdir()
        for f in list(core.PAYLOADS.values())+list(core.NOTEBOOKS):
            shutil.copy(BASE.parent/f,self.root/f)
        name=core.PAYLOADS["CORE_B64"]
        before=self.project.data(name).decode()
        self.project.save(name,before,before+"\n# test\n")
        self.project.sync_notebooks()
        for nb in core.NOTEBOOKS:
            cell="".join(json.loads(self.project.data(nb))["cells"][1]["source"])
            self.assertLessEqual(max(len(ln) for ln in cell.splitlines()), 250)
            for key,f in core.PAYLOADS.items():
                m=re.search(r'(?m)^'+key+r' = (?:"""\s*([A-Za-z0-9+/=\s]+?)\s*"""|"([^"]+)")$',cell)
                self.assertIsNotNone(m, key)
                raw=re.sub(r"\s+","",m.group(1) or m.group(2) or "")
                self.assertEqual(zlib.decompress(base64.b64decode(raw)),self.project.data(f))
        self.assertEqual(len(self.project.check()),3)


if __name__=="__main__":
    unittest.main()
