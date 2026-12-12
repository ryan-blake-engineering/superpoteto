"""Tests for evals/lib/baseline.py: committable baselines and arm-to-arm comparison."""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import baseline  # noqa: E402


def run(case, peak, cost, passed=True, error=None, **extra):
    return {"case": case, "run": 0, "peak_context": peak, "total_cost_usd": cost, "check_passed": passed,
            "error": error, "workspace": "/Users/someone/secret/path", "check_output": "cwd=/private/tmp/e-x",
            **extra}


class PublicRunTest(unittest.TestCase):
    def test_drops_machine_paths_and_keeps_metrics(self):
        public = baseline.public_run(run("a", 100, 0.5, subchecks={"passed": 1, "total": 1, "failed": []}))
        self.assertNotIn("workspace", public)
        self.assertNotIn("check_output", public)
        self.assertEqual(public["peak_context"], 100)
        self.assertEqual(public["subchecks"]["total"], 1)

    def test_public_record_keeps_pins_and_drops_paths(self):
        record = {"arm": "pstack", "model": "m", "claude_version": "1", "superpoteto_commit": "abc",
                  "upstream_commit": "def", "runs": [run("a", 1, 0.1)], "summary": {}}
        public = baseline.public_record(record)
        self.assertEqual(public["upstream_commit"], "def")
        self.assertNotIn("workspace", public["runs"][0])


class SpreadTest(unittest.TestCase):
    def test_median_min_max_ignoring_none(self):
        self.assertEqual(baseline.spread([3, None, 1, 2]), {"median": 2, "min": 1, "max": 3, "n": 3})

    def test_none_when_empty(self):
        self.assertIsNone(baseline.spread([None]))


class CompareTest(unittest.TestCase):
    def test_per_case_medians_pass_rate_and_peak_change(self):
        a = [run("x", 100, 1.0), run("x", 120, 1.2), run("x", 110, 1.1, passed=False)]
        b = [run("x", 50, 0.5), run("x", 60, 0.6), run("x", 55, 0.55)]
        rows = baseline.compare(a, b)
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertEqual(row["case"], "x")
        self.assertEqual(row["a"]["passed"], 2)
        self.assertEqual(row["b"]["passed"], 3)
        self.assertEqual(row["a"]["peak_context"]["median"], 110)
        self.assertEqual(row["b"]["peak_context"]["median"], 55)
        self.assertAlmostEqual(row["peak_change_pct"], -50.0)

    def test_errored_runs_count_as_runs_but_not_in_medians(self):
        a = [run("x", 100, 1.0), run("x", 999, 9.0, error="timeout")]
        row = baseline.compare(a, a)[0]
        self.assertEqual(row["a"]["runs"], 2)
        self.assertEqual(row["a"]["errors"], 1)
        self.assertEqual(row["a"]["peak_context"]["median"], 100)

    def test_overhead_change_against_a_no_plugin_floor(self):
        a = [run("x", 30, 0.3)]
        b = [run("x", 25, 0.3)]
        floor = [run("x", 20, 0.2), run("x", 22, 0.2), run("x", 18, 0.2)]
        row = baseline.compare(a, b, floor)[0]
        self.assertEqual(row["floor_peak"], 20)
        self.assertAlmostEqual(row["overhead_change_pct"], -50.0)

    def test_no_overhead_change_without_a_floor_or_when_a_is_at_the_floor(self):
        self.assertIsNone(baseline.compare([run("x", 30, 0.3)], [run("x", 25, 0.3)])[0]["overhead_change_pct"])
        row = baseline.compare([run("x", 20, 0.3)], [run("x", 25, 0.3)], [run("x", 20, 0.2)])[0]
        self.assertIsNone(row["overhead_change_pct"])

    def test_no_overhead_change_when_a_adds_too_little_above_the_floor_to_measure(self):
        # 5k above an 86k floor is under 10% of the floor: a percentage of it would only show noise.
        row = baseline.compare([run("x", 91, 1.0)], [run("x", 73, 1.0)], [run("x", 86, 1.0)])[0]
        self.assertEqual(row["floor_peak"], 86)
        self.assertIsNone(row["overhead_change_pct"])

    def test_cases_missing_from_one_arm_still_appear(self):
        rows = baseline.compare([run("x", 1, 0.1)], [run("y", 1, 0.1)])
        self.assertEqual([r["case"] for r in rows], ["x", "y"])
        self.assertIsNone(rows[0]["b"])
        self.assertIsNone(rows[0]["peak_change_pct"])


if __name__ == "__main__":
    unittest.main()
