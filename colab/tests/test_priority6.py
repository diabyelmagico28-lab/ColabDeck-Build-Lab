import unittest
from pathlib import Path
class NodeTests(unittest.TestCase):
    def test_workspace_ownership(self):
        base=Path(__file__).resolve().parents[2]/"ios/ColabDeck"
        s=(base/"Services/SessionManager.swift").read_text("utf8")
        self.assertIn("func ownerClient(",s)
        self.assertIn("matches.count == 1",s)
        for path in ["Views/Chat/ChatDetailView.swift","Views/Agent/AgentWorkspaceView.swift"]:
            text=(base/path).read_text("utf8")
            self.assertIn("session.ownerClient(",text)
            self.assertNotIn("?? activeRunClient",text)
    def test_multi_history(self):
        text=(Path(__file__).resolve().parents[2]/"ios/ColabDeck/Views/Agent/AgentWorkspaceView.swift").read_text("utf8")
        self.assertIn("session.historySources",text)
        self.assertIn("item.source",text)
        self.assertIn("item.run.workspaceID",text)
