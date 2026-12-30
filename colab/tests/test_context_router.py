import json
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as m  # noqa: E402


class ContextRouterTests(unittest.TestCase):
    def test_short_followup_converts_prior_story_into_video_order(self):
        recent = [
            {"role": "user", "content": "احكيلي فكرة قصة ماذا لو اختفى الانترنت من العالم ليوم واحد"},
            {"role": "assistant", "content": "فكرة رائعة: تبدأ بصمت الصباح وتوقف الإشارات والمستشفيات ثم تكيف الناس..."},
        ]
        for followup in ("يلا اعمله", "تمام حولها لفيديو", "خليه 3D بقى", "اعملي ده"):
            res = m._classify_chat_intent(followup, recent_messages=recent, use_llm=False)
            self.assertTrue(res["should_delegate"], f"Expected delegate for {followup!r}: {res}")
            self.assertEqual(res["suggested_action"], "video_studio", f"Expected video_studio for {followup!r}: {res}")
            self.assertIn("اختفى الانترنت", res["refined_goal"])

    def test_short_confirmation_carries_prior_coding_goal(self):
        recent = [
            {"role": "user", "content": "عايز ابني تطبيق آلة حاسبة بواجهة SwiftUI"},
            {"role": "assistant", "content": "نقدر نبنيها بشاشتين مع تاريخ العمليات."},
        ]
        res = m._classify_chat_intent("تمام نفذه", recent_messages=recent, use_llm=False)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "agent_run")
        self.assertIn("آلة حاسبة", res["refined_goal"])

    def test_known_store_portal_routes_to_browser_task_with_url(self):
        res = m._classify_chat_intent("ادخل على موقع هواوي وارفعلي التطبيق", use_llm=False)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "browser_task")
        self.assertIn("developer.huawei.com", res["extracted_url"] or "")

    def test_whatif_routes_to_video_studio(self):
        res = m._classify_chat_intent("ماذا لو اختفت الكهرباء عن مصر لمدة اسبوع", use_llm=False)
        self.assertTrue(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "video_studio")

    def test_greeting_stays_chat_even_with_video_history(self):
        recent = [
            {"role": "user", "content": "اعمل فيديو ماذا لو اختفى القمر"},
            {"role": "assistant", "content": "تم التجهيز."},
        ]
        res = m._classify_chat_intent("ازيك عامل ايه؟", recent_messages=recent, use_llm=False)
        self.assertFalse(res["should_delegate"])
        self.assertEqual(res["suggested_action"], "chat")

    def test_llm_router_receives_recent_messages_and_uses_refined_goal(self):
        captured = {}

        def fake_ollama(path, method="POST", payload=None, timeout=6.0):
            captured["payload"] = payload
            return {
                "message": {
                    "content": json.dumps({
                        "should_delegate": True,
                        "intent_category": "video_3d_production",
                        "primary_agent": "video_director",
                        "selected_agents": ["video_director", "script_writer"],
                        "suggested_action": "video_studio",
                        "confidence": 0.92,
                        "reason_ar": "المستخدم يطلب تحويل الفكرة السابقة لفيديو.",
                        "refined_goal": "فيديو ماذا لو توقفت الجاذبية لمدة دقيقة واحدة",
                    })
                }
            }

        recent = [
            {"role": "user", "content": "كنا بنتكلم عن ماذا لو توقفت الجاذبية لمدة دقيقة واحدة"},
            {"role": "assistant", "content": "هيحصل كذا وكذا."},
        ]
        with mock.patch.object(m, "TEST_MODE", False), mock.patch.object(m, "ollama_request_json", side_effect=fake_ollama):
            res = m._classify_chat_intent("اعملنا دي بقى بشكل حلو", recent_messages=recent, model="qwen2.5:7b", use_llm=True)

        self.assertIn("payload", captured)
        user_blob = captured["payload"]["messages"][-1]["content"]
        self.assertIn("الجاذبية", user_blob)
        self.assertEqual(res["classifier_source"], "ollama_llm")
        self.assertEqual(res["suggested_action"], "video_studio")
        self.assertIn("الجاذبية", res["refined_goal"])


if __name__ == "__main__":
    unittest.main()
