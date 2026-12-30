import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import agent_core as core
import colab_agent as agent


class MemoryRecovery(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory=Path(tmp.name)
        self.root=self.directory/"source"
        self.root.mkdir()

    def test_all_scopes_are_isolated_and_policy_cannot_be_bypassed(self):
        with patch.object(agent,"_memory_file",return_value=self.directory/"memory.json"):
            for scope in ("project","conversation","task","agent","decision","error_solution","user"):
                for pid in ("A","B",None):
                    agent.add_memory(agent.MemoryCreateRequest(scope=scope,project_id=pid,
                        content="RecoveryToken "+scope+" "+str(pid)))
            for pid in ("A","B",None):
                result=agent.search_memory_hybrid(agent.MemorySearchRequest(query="RecoveryToken",project_id=pid,top_k=30))
                self.assertTrue(result["results"])
                for item in result["results"]:
                    self.assertTrue(item["project_id"]==pid or (item["scope"]=="user" and item["project_id"] is None))
            agent.update_memory_policy(agent.MemoryPolicyRequest(scopes={"decision":False}))
            result=agent.search_memory_hybrid(agent.MemorySearchRequest(query="RecoveryToken",project_id="A",scopes=["decision"]))
            self.assertEqual(result["results"],[])

    def test_corruption_preserves_disk_and_tags_are_redacted(self):
        path=self.directory/"memory.json"
        with patch.object(agent,"_memory_file",return_value=path):
            secret="ghp_"+"A"*36
            agent.add_memory(agent.MemoryCreateRequest(content="safe",tags=[secret]))
            self.assertNotIn(secret,path.read_text(encoding="utf-8"))
            path.write_text("{broken",encoding="utf-8")
            with self.assertRaises(agent.HTTPException) as err:
                agent.add_memory(agent.MemoryCreateRequest(content="another"))
            self.assertEqual(err.exception.status_code,503)
            self.assertEqual(path.read_text(encoding="utf-8"),"{broken")

    def test_ranked_memory_retains_older_decisions(self):
        state={"tasks":[],"notes":[]}
        core.remember(state,"patch_file",{"path":"checkout.py"},None,"payment recovery fixed")
        for i in range(40):
            core.remember(state,"read_file",{"path":f"noise{i}.py"},None,"ok")
        result=core.recall(state,"paymentRecovery checkout")
        self.assertIn("checkout.py",[r["path"] for r in result["relevant"]])
        self.assertLessEqual(len(state["memory"]),128)

    def test_crash_after_edit_reconciles_without_replay(self):
        file=self.root/"app.py"
        file.write_text("answer = 1\n",encoding="utf-8")
        req=SimpleNamespace(goal="fix answer",max_steps=10,github_token="fake")
        original=core.Project.tool
        def interrupted(project,tool,args,approval):
            result=original(project,tool,args,approval)
            if tool=="patch_file":
                raise KeyboardInterrupt()
            return result
        def run(replies, approve=lambda *_:True):
            script=iter(replies)
            with patch.object(core,"discover",return_value=dict(branch="dev",sha="a"*40)),patch.object(core,"checkout",return_value=self.root):
                return core.develop(self.directory,req,None,lambda _:json.dumps(next(script)),approve,lambda *_:None,lambda:False)
        with patch.object(core.Project,"tool",interrupted):
            with self.assertRaises(KeyboardInterrupt):
                run([{"tasks":["fix"]},{"tool":"read_file","args":{"path":"app.py"}},
                     {"tool":"patch_file","args":{"path":"app.py","sha256":core.sha(file.read_bytes()),"old_text":"1","new_text":"2"}}])
        state=json.loads((self.directory/"task.json").read_text(encoding="utf-8"))
        self.assertEqual(state["pending_tool"]["tool"],"patch_file")
        self.assertIn("2",file.read_text())
        approvals=[]
        def approve(tool,args):
            approvals.append(tool)
            return True
        result=run([{"tool":"task_done","args":{"summary":"fixed"}},{"accepted":True,"summary":"reviewed"}],approve)
        self.assertIn("reviewed",result)
        self.assertIn("recover_development",approvals)
        self.assertNotIn("patch_file",approvals)
        self.assertEqual(len(core.Project(self.root).edits),1)
        state=json.loads((self.directory/"task.json").read_text(encoding="utf-8"))
        self.assertNotIn("pending_tool",state)
        self.assertEqual(state["tasks"][0]["files"],["app.py"])

    def test_undo_journal_recovers_flags(self):
        p=self.root/"app.py"
        p.write_bytes(b"x=1\n")
        project=core.Project(self.root)
        project.save("app.py","x=1\n","x=2\n")
        real=project.persist
        calls=0
        def interrupted():
            nonlocal calls
            calls+=1
            if calls==2:
                raise KeyboardInterrupt()
            real()
        with patch.object(project,"persist",interrupted):
            with self.assertRaises(KeyboardInterrupt):
                project.tool("undo",{},lambda *_:True)
        restored=core.Project(self.root)
        self.assertTrue(restored.edits[0]["undone"])
        self.assertTrue(restored.edits[1]["undo"])
        self.assertEqual(p.read_text(),"x=1\n")
        self.assertEqual(restored.changed(),{})


if __name__=="__main__":
    unittest.main()
