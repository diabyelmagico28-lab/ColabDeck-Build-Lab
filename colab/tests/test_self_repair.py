import json
import shutil
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import agent_core as core
import colab_agent as agent


class SelfRepair(unittest.TestCase):
    def setUp(self):
        td=tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        self.directory=Path(td.name)
        self.root=self.directory/"source"
        self.root.mkdir()
        self.project=core.Project(self.root)
        self.approve=lambda *_: True

    def put(self,name,text):
        p=self.root/name
        p.parent.mkdir(parents=True,exist_ok=True)
        p.write_bytes(text.encode())
        return p

    def test_invalid_candidates_do_not_mutate_or_request_approval(self):
        path=self.put("app.py","answer = 1\n")
        approvals=[]
        with self.assertRaisesRegex(ValueError,"Static check FAILED"):
            self.project.tool("patch_file",dict(path="app.py",old_text="1",new_text="(",sha256=core.sha(path.read_bytes())),
                              lambda *a:approvals.append(a))
        with self.assertRaisesRegex(ValueError,"Static check FAILED"):
            self.project.tool("create_file",dict(path="settings.json",content="{bad"),lambda *a:approvals.append(a))
        self.assertEqual(path.read_bytes(),b"answer = 1\n")
        self.assertFalse((self.root/"settings.json").exists())
        self.assertEqual(self.project.edits,[])
        self.assertEqual(approvals,[])

    def test_validation_aggregates_errors_and_never_claims_build(self):
        self.project.save("broken.py",None,"def wrong(\n")
        self.project.save("config.json",None,"{bad")
        self.project.save("conflict.swift",None,"<<<<<<< branch\n")
        report=self.project.validation_report()
        self.assertFalse(report["checks_passed"])
        self.assertFalse(report["build_performed"])
        self.assertEqual(set(report["issues"]),{"broken.py","config.json","conflict.swift"})
        self.assertEqual(report["issues"]["broken.py"]["line"],1)
        self.assertEqual(len(report["hashes"]),3)
        self.assertEqual(json.loads(self.project.tool("get_validation_report",{},self.approve)["content"]),report)

    def test_snapshot_unique_and_restore_conflict_is_non_destructive(self):
        a=self.put("a.py","x=1\n")
        b=self.put("b.py","x=1\n")
        first=self.project.save_snapshot("same")["snapshot_id"]
        second=self.project.save_snapshot("same")["snapshot_id"]
        self.assertNotEqual(first,second)
        for name in ("a.py","b.py"):
            self.project.save(name,"x=1\n","x=2\n")
        def race(*_):
            b.write_bytes(b"x=99\n")
        with self.assertRaisesRegex(ValueError,"Restore conflict after approval"):
            self.project.restore_snapshot(first,race)
        self.assertEqual(a.read_bytes(),b"x=2\n")
        self.assertEqual(b.read_bytes(),b"x=99\n")

    def test_snapshot_restore_reverts_approved_edits(self):
        a=self.put("a.py","x=1\n")
        snap=self.project.save_snapshot("before")["snapshot_id"]
        self.project.save("a.py","x=1\n","x=2\n")
        self.project.save("new.py",None,"y=3\n")
        result=self.project.restore_snapshot(snap,self.approve)
        self.assertEqual(result["restored"],["a.py","new.py"])
        self.assertEqual(a.read_bytes(),b"x=1\n")
        self.assertFalse((self.root/"new.py").exists())
        self.assertEqual(self.project.changed(),{})

    def test_notebook_review_uses_verified_fingerprints(self):
        base=Path(__file__).resolve().parents[2]
        for name in list(core.PAYLOADS.values())+list(core.NOTEBOOKS):
            to=self.root/name
            to.parent.mkdir(parents=True,exist_ok=True)
            shutil.copyfile(base/name,to)
        name=core.PAYLOADS["CORE_B64"]
        before=self.project.data(name).decode()
        # A tail-only append may change only a few compressed blocks in an
        # already-synchronized launcher; exercise compression near the start.
        after="# review-test\n"+before
        self.project.save(name,before,after)
        self.project.sync_notebooks()
        self.project.check()
        visible=self.project.review_diff()
        self.assertIn("verified embedded bytes",visible)
        self.assertIn("review-test",visible)
        for fingerprint in (core.sha(before.encode()), core.sha(after.encode())):
            self.assertEqual(visible.count(fingerprint), len(core.NOTEBOOKS))
        self.assertLess(len(visible),20000)
        self.assertGreater(len(self.project.diff()),len(visible)*5)

    def test_review_repair_and_receipts(self):
        path=self.put("app.py","answer=1\n")
        req=SimpleNamespace(goal="fix answer",max_steps=20,github_token="fake")
        def call(tool,**args): return dict(tool=tool,args=args)
        first_hash=core.sha(path.read_bytes())
        second_hash=core.sha(b"answer=2\n")
        replies=iter([dict(tasks=["fix"]),
                      call("read_file",path="app.py"),
                      call("patch_file",path="app.py",sha256=first_hash,old_text="1",new_text="2"),
                      call("task_done",summary="first"),
                      dict(accepted=False,summary="answer should be three"),
                      call("read_file",path="app.py"),
                      call("patch_file",path="app.py",sha256=second_hash,old_text="2",new_text="3"),
                      call("task_done",summary="corrected"),
                      dict(accepted=True,summary="verified")])
        with patch.object(core,"discover",return_value=dict(branch="dev",sha="a"*40)),patch.object(core,"checkout",return_value=self.root):
            answer=core.develop(self.directory,req,None,lambda _:json.dumps(next(replies)),
                                self.approve,lambda *_:None,lambda:False,repair_limit=2)
        self.assertIn("verified",answer)
        self.assertEqual(path.read_bytes(),b"answer=3\n")
        state=json.loads((self.directory/"task.json").read_text(encoding="utf-8"))
        self.assertEqual(sum(bool(t.get("repair")) for t in state["tasks"]),1)
        self.assertEqual(state["review_manifest"]["file_hashes"]["app.py"],core.sha(path.read_bytes()))
        core.build_preview(self.directory,"agent_1234567890")
        state["review_manifest"]["file_hashes"]["app.py"]="bad"
        (self.directory/"task.json").write_text(json.dumps(state),encoding="utf-8")
        with self.assertRaisesRegex(ValueError,"Review receipt"):
            core.build_preview(self.directory,"agent_1234567890")

    def test_quality_review_checks_successful_edits(self):
        req=agent.AgentRunRequest(model="test:7b",goal="fix source code",mode="single")
        evidence=[dict(role="assistant",content='{"tool":"patch_file","args":{"path":"app.py","old_text":"1","new_text":"2"}}'),
                  dict(role="user",content="Tool result (patch_file): Patched successfully: app.py")]
        with patch.object(agent,"_agent_inference",return_value='{"accepted":true}') as infer:
            self.assertTrue(agent._self_review("run",req,evidence,"done"))
            infer.assert_called_once()

    def test_truncated_diff_never_accepted_by_context_packer(self):
        prompt=[dict(role="system",content="Independent reviewer. Review this diff section against the goal."),
                dict(role="user",content="d"*20000)]
        with patch.object(agent,"_recommended_num_ctx",return_value=2048),patch.object(agent,"_detect_model_context",return_value=2048):
            with self.assertRaises(agent.AgentInferenceInterrupted):
                agent._pack_local_context("test",prompt)


if __name__=="__main__":
    unittest.main()
