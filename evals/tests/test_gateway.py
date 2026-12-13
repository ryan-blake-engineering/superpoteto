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

    def test_burst_compaction_off_still_flags_failover(self):
        found = gateway.warnings({"burst": {"running": True, "compaction_threshold": 0}, "base_url": None})
        self.assertEqual(len(found), 1)
        self.assertIn("failover", found[0])

    def test_base_url_is_flagged(self):
        self.assertEqual(len(gateway.warnings({"burst": {"running": False}, "base_url": "https://gw.example.com"})), 1)


if __name__ == "__main__":
    unittest.main()
