"""Tests for evals/run_eval.py: argument checks and resolving which upstream commit to stage."""
import contextlib
import io
import pathlib
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import run_eval  # noqa: E402


def commit(repo, message):
    subprocess.run(["git", "-C", str(repo), "commit", "-q", "--allow-empty", "-m", message], check=True)
    return subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()


class UpstreamRefTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = pathlib.Path(self.tmp.name)
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        for key, value in (("user.name", "t"), ("user.email", "t@example.com")):
            subprocess.run(["git", "-C", str(self.repo), "config", key, value], check=True)
        self.first = commit(self.repo, "first")
        subprocess.run(["git", "-C", str(self.repo), "checkout", "-q", "-b", "patch"], check=True)
        self.patch = commit(self.repo, "patch")

    def tearDown(self):
        self.tmp.cleanup()

    def test_a_branch_resolves_to_its_full_sha(self):
        self.assertEqual(run_eval.upstream_commit(self.repo, "patch"), self.patch)

    def test_an_unknown_ref_fails_instead_of_staging_the_pin(self):
        with self.assertRaises(subprocess.CalledProcessError):
            run_eval.upstream_commit(self.repo, "no-such-branch")

    def test_the_ref_is_only_for_the_pstack_arm(self):
        self.assertEqual(run_eval.parse_args(["--arm", "pstack", "--max-cost-usd", "1", "--upstream-ref", "patch"]).upstream_ref, "patch")
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            run_eval.parse_args(["--arm", "superpoteto", "--max-cost-usd", "1", "--upstream-ref", "patch"])


def parse(*extra):
    return run_eval.parse_args(["--arm", "pstack", "--max-cost-usd", "1", *extra])


def rejects(*extra):
    with contextlib.redirect_stderr(io.StringIO()):
        try:
            parse(*extra)
        except SystemExit:
            return True
    return False


class CompactionSettingsTest(unittest.TestCase):
    def test_no_settings_leave_claude_codes_defaults_alone(self):
        self.assertEqual(run_eval.compaction_env(parse()), {})

    def test_the_window_and_percentage_become_claude_code_env_vars(self):
        env = run_eval.compaction_env(parse("--compact-window", "100000", "--compact-pct", "50"))
        self.assertEqual(env, {"CLAUDE_CODE_AUTO_COMPACT_WINDOW": "100000", "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE": "50"})

    def test_a_window_below_claude_codes_minimum_is_refused_instead_of_silently_raised(self):
        self.assertTrue(rejects("--compact-window", "99999"))
        self.assertFalse(rejects("--compact-window", "100000"))

    def test_the_percentage_must_be_between_1_and_100(self):
        self.assertTrue(rejects("--compact-pct", "0"))
        self.assertTrue(rejects("--compact-pct", "101"))
        self.assertFalse(rejects("--compact-pct", "100"))

    def test_the_settings_are_recorded_with_the_run(self):
        self.assertEqual(run_eval.compaction_settings(parse("--compact-pct", "40")), {"window": None, "pct": 40})


class GatewayTest(unittest.TestCase):
    DIRECT = {"burst": {"running": False}, "base_url": None}
    BURST = {"burst": {"running": True, "compaction_threshold": 0}, "base_url": None}

    def test_require_direct_is_off_by_default(self):
        self.assertFalse(parse().require_direct)
        self.assertTrue(parse("--require-direct").require_direct)

    def test_a_direct_path_never_stops_a_run(self):
        self.assertIsNone(run_eval.gateway_refusal(self.DIRECT, require_direct=True))

    def test_a_gateway_stops_a_run_only_when_direct_is_required(self):
        self.assertIsNone(run_eval.gateway_refusal(self.BURST, require_direct=False))
        self.assertIn("Claude Burst", run_eval.gateway_refusal(self.BURST, require_direct=True))

    def test_other_models_lists_only_unexpected_ones(self):
        rows = [{"models": {"claude-opus-5-5": 9}}, {"models": {"claude-opus-5-5": 3, "gpt-x": 2}}, {}]
        self.assertEqual(run_eval.other_models(rows, "claude-opus-5-5"), {"gpt-x": 2})


if __name__ == "__main__":
    unittest.main()


class CompanionTest(unittest.TestCase):
    INFO = {"name": "context-mode", "version": "2.2.20", "tools": ["mcp__plugin_superpoteto_context-mode__*"]}

    def test_no_companion_adds_no_flags(self):
        self.assertEqual(run_eval.companion_flags(None), [])

    def test_a_companion_starts_its_real_servers_and_grants_their_tools(self):
        self.assertEqual(run_eval.companion_flags(self.INFO),
                         ["--mocks", "off", "--allow-tools", "mcp__plugin_superpoteto_context-mode__*"])

    def test_the_run_label_names_the_companion(self):
        self.assertEqual(run_eval.run_label("superpoteto", None), "superpoteto")
        self.assertEqual(run_eval.run_label("superpoteto", self.INFO), "superpoteto+context-mode")

    def test_the_companion_path_is_parsed(self):
        args = run_eval.parse_args(["--arm", "superpoteto", "--max-cost-usd", "1", "--companion", "/x/cm"])
        self.assertEqual(args.companion, pathlib.Path("/x/cm"))
