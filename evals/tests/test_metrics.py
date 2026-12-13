"""Tests for evals/lib/metrics.py: what one eval run's trace says about context and tokens."""
import json
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import metrics  # noqa: E402


def assistant(msg_id, context, *, parent=None, blocks=()):
    """One streamed assistant row whose usage adds up to `context` tokens."""
    return {
        "type": "assistant",
        "parent_tool_use_id": parent,
        "message": {
            "id": msg_id,
            "content": list(blocks),
            "usage": {
                "input_tokens": 2,
                "cache_creation_input_tokens": context - 2 - 100,
                "cache_read_input_tokens": 100,
                "output_tokens": 10,
            },
        },
    }


def tool_use(tool_id, name):
    return {"type": "tool_use", "id": tool_id, "name": name, "input": {}}


def tool_result(tool_id, text, *, parent=None):
    return {
        "type": "user",
        "parent_tool_use_id": parent,
        "message": {"content": [{"type": "tool_result", "tool_use_id": tool_id, "content": text}]},
    }


RESULT = {
    "type": "result",
    "num_turns": 3,
    "total_cost_usd": 1.25,
    "usage": {
        "input_tokens": 6,
        "cache_creation_input_tokens": 5000,
        "cache_read_input_tokens": 20000,
        "output_tokens": 300,
    },
}


class ParseTraceTest(unittest.TestCase):
    def test_skips_blank_and_invalid_lines(self):
        lines = [json.dumps({"type": "system"}), "", "not json", json.dumps(RESULT)]
        self.assertEqual([r["type"] for r in metrics.parse_trace(lines)], ["system", "result"])


class PeakContextTest(unittest.TestCase):
    def test_peak_is_largest_main_thread_call(self):
        rows = [assistant("m1", 9000), assistant("m2", 15000), assistant("m3", 12000)]
        self.assertEqual(metrics.peak_context(rows), 15000)

    def test_subagent_calls_do_not_count_toward_main_peak(self):
        rows = [assistant("m1", 9000), assistant("s1", 80000, parent="toolu_agent")]
        self.assertEqual(metrics.peak_context(rows), 9000)

    def test_no_assistant_rows_means_zero(self):
        self.assertEqual(metrics.peak_context([RESULT]), 0)


class AssistantCallsTest(unittest.TestCase):
    def test_streamed_duplicates_of_one_message_count_once(self):
        rows = [assistant("m1", 9000), assistant("m1", 9000), assistant("m2", 9500)]
        self.assertEqual(metrics.main_thread_calls(rows), 2)


class CompactionsTest(unittest.TestCase):
    def test_counts_compact_boundaries(self):
        rows = [{"type": "system", "subtype": "compact_boundary"}, {"type": "system", "subtype": "init"},
                {"type": "system", "subtype": "compact_boundary"}]
        self.assertEqual(metrics.compactions(rows), 2)

    def test_records_the_context_size_each_compaction_started_from(self):
        rows = [{"type": "system", "subtype": "compact_boundary", "compact_metadata": {"trigger": "auto", "pre_tokens": 61000}},
                {"type": "system", "subtype": "compact_boundary"},
                {"type": "system", "subtype": "compact_boundary", "compact_metadata": {"trigger": "auto", "pre_tokens": 58000}}]
        self.assertEqual(metrics.compaction_pre_tokens(rows), [61000, None, 58000])
        self.assertIn("compaction_pre_tokens", metrics.summarize(rows))


class ToolOutputTest(unittest.TestCase):
    def test_sums_main_thread_tool_output_by_tool(self):
        rows = [
            assistant("m1", 9000, blocks=[tool_use("t1", "Bash"), tool_use("t2", "Read")]),
            tool_result("t1", "x" * 300),
            tool_result("t2", [{"type": "text", "text": "y" * 50}]),
            assistant("m2", 9500, blocks=[tool_use("t3", "Bash")]),
            tool_result("t3", "z" * 20),
        ]
        self.assertEqual(metrics.tool_output_chars(rows), {"Bash": 320, "Read": 50})

    def test_ignores_subagent_tool_output(self):
        rows = [
            assistant("s1", 9000, parent="toolu_agent", blocks=[tool_use("t9", "Bash")]),
            tool_result("t9", "x" * 999, parent="toolu_agent"),
        ]
        self.assertEqual(metrics.tool_output_chars(rows), {})


class SummarizeTest(unittest.TestCase):
    def test_summary_combines_trace_and_result_figures(self):
        rows = [assistant("m1", 9000), assistant("m2", 15000), RESULT]
        summary = metrics.summarize(rows)
        self.assertEqual(summary["peak_context"], 15000)
        self.assertEqual(summary["final_context"], 15000)
        self.assertEqual(summary["main_thread_calls"], 2)
        self.assertEqual(summary["num_turns"], 3)
        self.assertEqual(summary["total_cost_usd"], 1.25)
        self.assertEqual(summary["billed_tokens"], {"input": 6, "cache_write": 5000, "cache_read": 20000, "output": 300})

    def test_missing_result_row_leaves_result_figures_empty(self):
        summary = metrics.summarize([assistant("m1", 9000)])
        self.assertIsNone(summary["total_cost_usd"])
        self.assertIsNone(summary["billed_tokens"])


class ContextBeforeFirstEditTest(unittest.TestCase):
    def test_context_of_the_first_main_thread_call_that_edits(self):
        rows = [
            assistant("m1", 9_000, blocks=[tool_use("t1", "Read")]),
            assistant("m2", 12_000, blocks=[tool_use("t2", "Edit")]),
            assistant("m3", 15_000, blocks=[tool_use("t3", "Write")]),
        ]
        self.assertEqual(metrics.context_before_first_edit(rows), 12_000)

    def test_write_and_notebook_edits_count(self):
        rows = [assistant("m1", 9_000, blocks=[tool_use("t1", "NotebookEdit")])]
        self.assertEqual(metrics.context_before_first_edit(rows), 9_000)

    def test_subagent_edits_are_ignored(self):
        rows = [
            assistant("s1", 3_000, parent="task", blocks=[tool_use("t1", "Edit")]),
            assistant("m1", 20_000, blocks=[tool_use("t2", "Write")]),
        ]
        self.assertEqual(metrics.context_before_first_edit(rows), 20_000)

    def test_none_when_nothing_was_edited(self):
        rows = [assistant("m1", 9_000, blocks=[tool_use("t1", "Bash")])]
        self.assertIsNone(metrics.context_before_first_edit(rows))

    def test_summarize_includes_it(self):
        self.assertIn("context_before_first_edit", metrics.summarize([]))


class AbandonedSubagentsTest(unittest.TestCase):
    def result(self, killed):
        return {"type": "result", "subagent_stats": {"spawned": 2, "killed": killed}}

    def test_counts_subagents_the_system_killed_when_the_session_ended(self):
        rows = [self.result({"parent": 0, "user": 0, "system": 1})]
        self.assertEqual(metrics.abandoned_subagents(rows), 1)

    def test_zero_when_none_were_killed(self):
        self.assertEqual(metrics.abandoned_subagents([self.result({"parent": 1, "user": 0, "system": 0})]), 0)

    def test_zero_without_subagent_stats(self):
        self.assertEqual(metrics.abandoned_subagents([{"type": "result"}]), 0)
        self.assertEqual(metrics.abandoned_subagents([]), 0)

    def test_summarize_includes_it(self):
        self.assertIn("abandoned_subagents", metrics.summarize([]))


if __name__ == "__main__":
    unittest.main()


def model_row(msg_id, model, *, parent=None):
    row = assistant(msg_id, 1000, parent=parent)
    row["message"]["model"] = model
    return row


class ModelsTest(unittest.TestCase):
    def test_counts_each_call_once_per_model_main_and_subagent(self):
        rows = [model_row("m1", "claude-opus-5-5"), model_row("m1", "claude-opus-5-5"),
                model_row("m2", "claude-opus-5-5"), model_row("s1", "claude-sonnet-5-5", parent="t1")]
        self.assertEqual(metrics.models(rows), {"claude-opus-5-5": 2, "claude-sonnet-5-5": 1})

    def test_rows_without_a_model_are_ignored(self):
        self.assertEqual(metrics.models([assistant("m1", 1000)]), {})

    def test_summarize_reports_models(self):
        self.assertEqual(metrics.summarize([model_row("m1", "claude-opus-5-5"), RESULT])["models"], {"claude-opus-5-5": 1})

