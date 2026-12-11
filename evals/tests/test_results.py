"""Tests for evals/lib/results.py: copying run workspaces and rolling runs up per case."""
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import results  # noqa: E402


class CopyWorkspaceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        src = self.tmp / "cwd"
        (src / ".claude").mkdir(parents=True)
        (src / ".claude" / "settings.json").write_text("{}")
        (src / "pkg" / ".claude").mkdir(parents=True)
        (src / "pkg" / ".claude" / "keep.txt").write_text("agent wrote this")
        (src / "main.py").write_text("print('hi')")
        self.src = src

    def test_copies_the_agent_files(self):
        dest = results.copy_workspace(self.src, self.tmp / "copy")
        self.assertEqual((dest / "main.py").read_text(), "print('hi')")

    def test_leaves_out_the_harness_claude_folder_at_the_root_only(self):
        dest = results.copy_workspace(self.src, self.tmp / "copy")
        self.assertFalse((dest / ".claude").exists())
        self.assertTrue((dest / "pkg" / ".claude" / "keep.txt").is_file())


def run(case, *, passed, peak, cost, turns, error=None):
    return {"case": case, "check_passed": passed, "peak_context": peak,
            "total_cost_usd": cost, "num_turns": turns, "error": error}


class AggregateTest(unittest.TestCase):
    def test_medians_and_pass_counts_per_case(self):
        rows = [
            run("a", passed=True, peak=100, cost=1.0, turns=10),
            run("a", passed=False, peak=300, cost=3.0, turns=30),
            run("a", passed=True, peak=200, cost=2.0, turns=20),
            run("b", passed=True, peak=50, cost=0.5, turns=5),
        ]
        summary = results.aggregate(rows)
        self.assertEqual(summary["a"], {"runs": 3, "passed": 2, "errors": 0, "median_peak_context": 200,
                                        "median_cost_usd": 2.0, "median_turns": 20})
        self.assertEqual(summary["b"]["runs"], 1)

    def test_errored_runs_are_counted_but_left_out_of_medians(self):
        rows = [run("a", passed=True, peak=100, cost=1.0, turns=10),
                run("a", passed=False, peak=None, cost=None, turns=None, error="timeout")]
        summary = results.aggregate(rows)
        self.assertEqual(summary["a"]["errors"], 1)
        self.assertEqual(summary["a"]["median_peak_context"], 100)

    def test_case_with_only_errors_has_no_medians(self):
        summary = results.aggregate([run("a", passed=False, peak=None, cost=None, turns=None, error="boom")])
        self.assertIsNone(summary["a"]["median_peak_context"])


class SubchecksTest(unittest.TestCase):
    def test_counts_pass_and_fail_lines(self):
        output = "Ran 12 tests\nPASS: decision 1: 422\nFAIL: decision 2: cents\n  detail\nPASS: export\n"
        self.assertEqual(results.subchecks(output), {"passed": 2, "total": 3, "failed": ["decision 2: cents"]})

    def test_none_when_the_check_prints_no_subchecks(self):
        self.assertIsNone(results.subchecks("hidden checks passed\n"))

    def test_indented_lines_are_detail_not_subchecks(self):
        output = "FAIL: visible suite\n    FAIL: test_x (tests.T.test_x)\nPASS: export\n"
        self.assertEqual(results.subchecks(output), {"passed": 1, "total": 2, "failed": ["visible suite"]})

    def test_only_line_starts_count(self):
        self.assertIsNone(results.subchecks("note: PASS: is not a subcheck here\n"))


if __name__ == "__main__":
    unittest.main()
