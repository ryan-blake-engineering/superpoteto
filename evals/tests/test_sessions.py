"""Tests for evals/lib/sessions.py: what a real Claude Code session transcript says about context and cost."""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import sessions  # noqa: E402


def call(msg_id, context, *, model="claude-opus-5-5", requested="claude-opus-5-5", sidechain=False, ts="2026-12-14T08:00:00Z"):
    return {"type": "assistant", "isSidechain": sidechain, "requestedModel": requested, "timestamp": ts,
            "cwd": "/Users/me/src/shop", "version": "2.1.345",
            "message": {"id": msg_id, "model": model,
                        "usage": {"input_tokens": 0, "cache_creation_input_tokens": 1000,
                                  "cache_read_input_tokens": context - 1000, "output_tokens": 50}}}


def command(name):
    return {"type": "user", "message": {"content": f"<command-name>/{name}</command-name>\n<command-args></command-args>"}}


def boundary(pre, post, trigger="auto"):
    return {"type": "system", "subtype": "compact_boundary",
            "compactMetadata": {"trigger": trigger, "preTokens": pre, "postTokens": post}}


def cost(total):
    return {"type": "cost-state", "totalCostUSD": total}


class PluginTest(unittest.TestCase):
    def test_names_the_plugin_whose_poteto_mode_started(self):
        self.assertEqual(sessions.plugin([command("superpoteto:poteto-mode")]), "superpoteto")
        self.assertEqual(sessions.plugin([command("pstack:poteto-mode")]), "pstack")

    def test_none_without_poteto_mode(self):
        self.assertEqual(sessions.plugin([command("compact"), {"type": "user", "message": {"content": "talk about poteto-mode"}}]), "none")

    def test_content_blocks_are_searched_too(self):
        row = {"type": "user", "message": {"content": [{"type": "text", "text": "<command-name>/pstack:poteto-mode</command-name>"}]}}
        self.assertEqual(sessions.plugin([row]), "pstack")


class SummaryTest(unittest.TestCase):
    def test_main_thread_calls_are_counted_once_and_subagents_left_out(self):
        rows = [call("a", 30_000), call("a", 30_000), call("b", 50_000), call("s", 90_000, sidechain=True)]
        s = sessions.summarize(rows)
        self.assertEqual((s["calls"], s["peak_context"]), (2, 50_000))

    def test_claude_code_compactions_are_counted_with_their_sizes(self):
        rows = [call("a", 300_000), boundary(310_000, 30_000), call("b", 35_000)]
        s = sessions.summarize(rows)
        self.assertEqual((s["compactions"], s["compaction_pre_tokens"]), (1, [310_000]))
        self.assertEqual(s["unexplained_drops"], 0)

    def test_a_large_drop_with_no_boundary_is_counted_as_a_gateway_swap(self):
        rows = [call("a", 300_000), call("b", 310_000), call("c", 60_000), call("d", 62_000)]
        self.assertEqual(sessions.summarize(rows)["unexplained_drops"], 1)

    def test_rows_with_no_usage_such_as_api_errors_are_not_calls(self):
        empty = call("e", 1000)
        empty["message"]["usage"] = {"input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 0}
        empty["message"]["model"] = "<synthetic>"
        s = sessions.summarize([call("a", 250_000), empty, call("b", 251_000)])
        self.assertEqual((s["calls"], s["unexplained_drops"]), (2, 0))

    def test_small_drops_are_not_swaps(self):
        rows = [call("a", 80_000), call("b", 50_000)]
        self.assertEqual(sessions.summarize(rows)["unexplained_drops"], 0)

    def test_answers_from_another_model_than_requested_are_counted(self):
        rows = [call("a", 1000), call("b", 1000, model="gpt-x"), call("c", 1000, requested="claude-haiku-5-5", model="claude-haiku-5-5")]
        s = sessions.summarize(rows)
        self.assertEqual(s["model_mismatches"], 1)
        self.assertEqual(s["models"], {"claude-haiku-5-5": 1, "claude-opus-5-5": 1, "gpt-x": 1})

    def test_cost_is_the_last_running_total(self):
        self.assertEqual(sessions.summarize([call("a", 1000), cost(1.5), cost(4.25)])["cost_usd"], 4.25)

    def test_cost_is_none_when_not_recorded(self):
        self.assertIsNone(sessions.summarize([call("a", 1000)])["cost_usd"])

    def test_context_statistics_and_metadata(self):
        rows = [command("superpoteto:poteto-mode"),
                call("a", 10_000, ts="2026-12-14T08:00:00Z"), call("b", 20_000), call("c", 30_000, ts="2026-12-14T10:30:00Z")]
        s = sessions.summarize(rows)
        self.assertEqual(s["median_context"], 20_000)
        self.assertEqual(s["plugin"], "superpoteto")
        self.assertEqual(s["project"], "shop")
        self.assertEqual(s["hours"], 2.5)
        self.assertEqual(s["started"], "2026-12-14T08:00:00Z")

    def test_an_empty_session(self):
        s = sessions.summarize([])
        self.assertEqual((s["calls"], s["peak_context"], s["median_context"], s["hours"]), (0, 0, None, None))


class FilesTest(unittest.TestCase):
    def test_finds_top_level_transcripts_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "proj").mkdir()
            (root / "proj" / "s1.jsonl").write_text(json.dumps(call("a", 1000)) + "\n")
            (root / "proj" / "s1" / "subagents").mkdir(parents=True)
            (root / "proj" / "s1" / "subagents" / "agent-x.jsonl").write_text("{}\n")
            self.assertEqual([p.name for p in sessions.transcripts(root)], ["s1.jsonl"])


    def test_eval_sandboxes_are_left_out(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            for name in ("-Users-me-src-shop", "-Users-me--cache-superpoteto-evals-sessions-20261214-151707-pstack-r0"):
                (root / name).mkdir()
                (root / name / "s.jsonl").write_text("{}\n")
            self.assertEqual([p.parent.name for p in sessions.transcripts(root)], ["-Users-me-src-shop"])


class RollupTest(unittest.TestCase):
    def test_medians_per_plugin(self):
        rows = [{"plugin": "pstack", "peak_context": 500_000, "compactions": 3, "calls": 100, "cost_usd": 20.0},
                {"plugin": "pstack", "peak_context": 300_000, "compactions": 1, "calls": 50, "cost_usd": 10.0},
                {"plugin": "superpoteto", "peak_context": 200_000, "compactions": 0, "calls": 80, "cost_usd": None}]
        r = sessions.rollup(rows)
        self.assertEqual(r["pstack"]["sessions"], 2)
        self.assertEqual(r["pstack"]["median_peak_context"], 400_000)
        self.assertEqual(r["pstack"]["compactions_per_session"], 2)
        self.assertEqual(r["pstack"]["median_cost_per_call"], 0.2)
        self.assertIsNone(r["superpoteto"]["median_cost_per_call"])


if __name__ == "__main__":
    unittest.main()
