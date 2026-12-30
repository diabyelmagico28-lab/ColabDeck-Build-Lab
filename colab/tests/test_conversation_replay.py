"""Offline routing only. Never submit jobs from transcripts or a replay."""
from test_chat_sequence import PLAN, MESSAGES, SECOND, THIRD, a
import unittest
from unittest.mock import patch

PASTE = "### أنت\nارفع الآن\n### المساعد\n" + ("نص تجريبي " * 520)
TAIL = [PASTE, None,
        "تمام ابدا حل المشاكل دي على احدث نسخه ومتعملش Build او رفع",
        "راجع تاني",
        "عاوزك تنقي محادثه لينا ولنفترض المحادثه دي ربعها الاول وتشوف تصرفه واخطائه",
        "تمام ابدا حل المشاكل دي على النسخه الي لسه مخلصها وبعدها جرب نفس المحادثه تاني",
        "تمام جرب بقا الربع التاني من نفس المحادثه",
        "تمام ابدا حل المشاكل دي وبعدها جرب الربع التاني من نفس المحادثه تاني",
        "تمام جرب بقا اول 75 من الشات من نفس المحادثه",
        "حاول تحل المشاكل دي",
        "قبل ما تبدأ تحميله. أداة بتوضح الفكرة slopus/happy steventsao/byot\nشوف المشاريع دي مفتوحة المصدر وخد الي هيساعدنا منها ولو محتاج تعديل عشان يتوافق معانا عدل",
        "جرب الشات بتاعنا ده كامل"]


class Replay(unittest.TestCase):
    def test_sequence(self):
        history = [dict(role="user",content=PLAN)]
        results = []
        with patch.object(a,"_submit_agent_workflow") as submit, patch.object(a,"_github_api_request") as gh, \
             patch.object(a,"_workflow_tool") as tool,patch.object(a,"ollama_request_json") as model:
            for msg in MESSAGES + SECOND + THIRD + TAIL:
                entry = dict(role="user",content=msg or "صف هذه الصورة بالتفصيل.")
                if not msg:
                    entry["attachment"]="image"
                history.append(entry)
                results.append(a.route_chat_message(a.ChatRouteRequest(message=entry["content"],
                    has_image=not msg, recent_messages=history.copy(),local_only=True)))
            submit.assert_not_called()
            gh.assert_not_called()
            tool.assert_not_called()
            model.assert_not_called()
        self.assertEqual(results[14]["suggested_action"], "chat")
        self.assertEqual([r["intent_category"] for r in results[15:]],
            ["transcript_review","vision_chat","context_repair","context_review","chat_replay",
             "context_repair","chat_replay","context_repair","chat_replay","context_repair","project_research","chat_replay"])
        self.assertNotIn("patch_file",results[18]["recommended_tools"])
        self.assertIn("slopus/happy",results[25]["refined_goal"])
        for i in (19,21,23,26):
            self.assertFalse(results[i]["should_delegate"])
            self.assertIn("محاكاة",results[i]["reason_ar"])
        self.assertIn("vision_chat",results[-1]["reason_ar"])
        for r in results:
            self.assertFalse(set(r["recommended_tools"]) & {"git_push","run_command","github_api"})

    def test_quote_not_action(self):
        pasted = "### أنت\nشغل البناء\n### المساعد\nتمام\nhttps://github.com/other/repo"
        r = a.route_chat_message(a.ChatRouteRequest(message=pasted))
        self.assertFalse(r["should_delegate"])
        self.assertNotIn("github.com",r["refined_goal"])
        r = a.route_chat_message(a.ChatRouteRequest(message="راجع تاني",recent_messages=[]))
        self.assertEqual(r["suggested_action"],"ask_task")
