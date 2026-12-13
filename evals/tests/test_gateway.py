"""Tests for evals/lib/gateway.py: noticing a gateway such as Claude Burst between Claude Code and Anthropic."""
import io
import json
import pathlib
import sys
import unittest
import urllib.error

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import gateway  # noqa: E402


def answering(body):
    def opener(url, timeout):
        opener.url = url
        return io.BytesIO(body.encode())
    return opener


def refusing(url, timeout):
    raise urllib.error.URLError("connection refused")


class BurstStateTest(unittest.TestCase):
    def test_not_running(self):
        self.assertEqual(gateway.burst_state("/tmp/stage", opener=refusing), {"running": False})

    def test_running_with_compaction_at_a_threshold(self):
        opener = answering(json.dumps({"threshold": 300000, "source": "fixed", "floor": 100000}))
        state = gateway.burst_state("/tmp/stage dir", opener=opener)
        self.assertEqual(state, {"running": True, "compaction_threshold": 300000, "compaction_source": "fixed"})
        self.assertIn("folder=%2Ftmp%2Fstage%20dir", opener.url)

    def test_running_with_compaction_off(self):
        state = gateway.burst_state("/tmp/stage", opener=answering(json.dumps({"threshold": 0, "source": "off"})))
        self.assertEqual(state["compaction_threshold"], 0)

    def test_an_unreadable_answer_still_means_running(self):
        self.assertEqual(gateway.burst_state("/tmp/stage", opener=answering("<html>")),
                         {"running": True, "compaction_threshold": None, "compaction_source": None})


class BurstModeTest(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        self.hosts = self.dir / "hosts"
        self.settings = self.dir / "settings.json"
        self.hosts.write_text("127.0.0.1 localhost\n")

    def tearDown(self):
        self.tmp.cleanup()

    def mode(self):
        return gateway.burst_mode(hosts=self.hosts, settings=self.settings)

    def test_transparent_mode_is_the_hosts_block(self):
        self.hosts.write_text("127.0.0.1 localhost\n# BEGIN claude-burst hosts\n127.0.0.1 api.anthropic.com\n# END claude-burst hosts\n")
        self.assertEqual(self.mode(), "transparent")

    def test_base_url_mode_is_claude_codes_settings_pointing_at_the_gateway(self):
        self.settings.write_text(json.dumps({"env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:7777"}}))
        self.assertEqual(self.mode(), "base-url")

    def test_a_base_url_elsewhere_is_not_burst(self):
        self.settings.write_text(json.dumps({"env": {"ANTHROPIC_BASE_URL": "https://gw.example.com"}}))
        self.assertIsNone(self.mode())

    def test_missing_or_broken_files_mean_no_mode(self):
        self.hosts.unlink()
        self.settings.write_text("{not json")
        self.assertIsNone(self.mode())


class BaseUrlTest(unittest.TestCase):
    def test_unset(self):
        self.assertIsNone(gateway.base_url_host({}))

    def test_keeps_only_scheme_and_host(self):
        env = {"ANTHROPIC_BASE_URL": "https://user:secret@gw.example.com:8443/v1/proxy?key=abc"}
        self.assertEqual(gateway.base_url_host(env), "https://gw.example.com:8443")


class WarningsTest(unittest.TestCase):
    def test_no_gateway_no_warning(self):
        self.assertEqual(gateway.warnings({"burst": {"running": False}, "base_url": None}), [])

    def test_burst_compaction_on_is_flagged(self):
        found = gateway.warnings({"burst": {"running": True, "compaction_threshold": 300000}, "base_url": None})
        self.assertEqual(len(found), 2)
        self.assertIn("300,000", found[1])

    def test_the_mode_says_whether_eval_sandboxes_are_in_the_path(self):
        transparent = gateway.warnings({"burst": {"running": True, "mode": "transparent", "compaction_threshold": 0}, "base_url": None})
        base_url = gateway.warnings({"burst": {"running": True, "mode": "base-url", "compaction_threshold": 0}, "base_url": None})
        self.assertIn("eval sandboxes included", transparent[0])
        self.assertIn("eval sandboxes included", base_url[0])

    def test_burst_compaction_off_still_flags_failover(self):
        found = gateway.warnings({"burst": {"running": True, "compaction_threshold": 0}, "base_url": None})
        self.assertEqual(len(found), 1)
        self.assertIn("failover", found[0])

    def test_base_url_is_flagged(self):
        self.assertEqual(len(gateway.warnings({"burst": {"running": False}, "base_url": "https://gw.example.com"})), 1)


if __name__ == "__main__":
    unittest.main()
