from pathlib import Path
import unittest


class ChatWiring(unittest.TestCase):
    folder = Path(__file__).resolve().parents[2]/"ios/ColabDeck/Views/Chat"

    def test_project_sections(self):
        source=(self.folder/"ChatListView.swift").read_text("utf8")
        self.assertIn("Dictionary(grouping: filteredConversations",source)
        self.assertIn("SessionStatusBadge(id: conv.id)",source)
        self.assertIn("groupByProject",source)

    def test_activity_read_only(self):
        source=(self.folder/"ChatDetailView.swift").read_text("utf8")
        self.assertIn("RunActivitySheet(run: run",source)
        sheet=source.split("private struct RunActivitySheet: View")[1]
        self.assertIn("client.agentActivity",sheet)
        self.assertNotIn("approveAgentAction",sheet)
        self.assertNotIn("publishFileReview",sheet)
        self.assertIn("DevelopmentProgress(run: run",source)
