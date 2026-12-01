"""Unit tests for the model listing and the extra smoke checks. Invented models, no network."""
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import list_models as lm  # noqa: E402
import smoke_extra as se  # noqa: E402


def model(mid, eps=("/chat/completions",), state="enabled", kind="chat"):
    return {"id": mid, "supported_endpoints": list(eps), "policy": {"state": state},
            "capabilities": {"type": kind, "limits": {"max_context_window_tokens": 9, "max_output_tokens": 3}}}


class ListTests(unittest.TestCase):
    def test_claude_line_is_as_before(self):
        self.assertEqual(
            lm.report([model("claude-a-1", ["/v1/messages"])], None),
            [f"{'claude-a-1':32} ctx=9 out=3 policy=enabled endpoints=/v1/messages"])

    def test_claude_first_then_chat_models_only(self):
        out = "\n".join(lm.report([model("vendor-a"), model("claude-a"), model("embed-a", kind="embeddings")],
                                  lambda _: lm.CHAT))
        self.assertLess(out.index("claude-a"), out.index("vendor-a"))
        self.assertNotIn("embed-a", out)

    def test_advice(self):
        both = [lm.CHAT, lm.RESPONSES]
        for m, route, want in (
                (model("a"), lm.CHAT, "--extra a"),
                (model("a", both), lm.CHAT, "--extra a@responses"),
                (model("a", both), lm.RESPONSES, "--extra a"),
                (model("a", [lm.RESPONSES]), lm.CHAT, "--extra a@responses"),
                (model("a", state=None), lm.CHAT, "--extra a")):
            self.assertEqual(lm.advice(m, route), want)
        self.assertIn("disabled", lm.advice(model("a", state="disabled"), lm.CHAT))
        self.assertIn("can't be used", lm.advice(model("a", [lm.MESSAGES]), lm.CHAT))
        self.assertIn("can't be used", lm.advice(model("a"), lm.RESPONSES))
        self.assertIn("unexpected id", lm.advice(model("A b"), lm.CHAT))

    def test_sparse_entries_do_not_crash(self):
        lm.report([{"id": "a", "policy": None, "capabilities": None, "supported_endpoints": None}], lambda _: lm.CHAT)

    def test_warnings(self):
        got = lm.warnings([model("claude-a"), model("b", state="disabled")], ["claude-a", "b@responses", "gone"])
        self.assertEqual(len(got), 2)
        self.assertIn("b is configured but disabled", got[0])
        self.assertIn("gone is configured but Copilot doesn't list it", got[1])


class SmokeTests(unittest.TestCase):
    def test_round_trip_replays_the_answer_unchanged(self):
        content = [{"type": "thinking", "thinking": "t", "signature": "s"},
                   {"type": "tool_use", "id": "t1", "name": "get_time", "input": {"tz": "UTC"}}]
        b = se.round_trip("m", json.dumps({"content": content}))
        self.assertEqual(b["messages"][1]["content"], content)
        self.assertEqual(b["messages"][2]["content"][0]["tool_use_id"], "t1")

    def test_round_trip_needs_a_tool_call(self):
        for text in ("", "nope", "[]", '{"content": null}', '{"content": [{"type": "text", "text": "x"}]}'):
            self.assertIsNone(se.round_trip("m", text))

    def test_has_text_reads_text_blocks_only(self):
        self.assertTrue(se.has_text("41", '{"content": [{"type": "text", "text": "41"}]}'))
        self.assertFalse(se.has_text("41", '{"content": [{"type": "thinking", "thinking": "41"}]}'))
        self.assertFalse(se.has_text("41", '{"error": {"message": "41"}}'))


if __name__ == "__main__":
    unittest.main()
