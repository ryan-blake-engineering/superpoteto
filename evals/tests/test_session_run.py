import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "lib"))

import session_run  # noqa: E402

SID = "19b43d1d-3c0f-4186-9294-4efc4f1e30f7"
OTHER = "60214524-9b40-45f2-b8ae-eef9397afee0"


def log_line(event, sid=SID, rest=""):
    return f"2026-12-14T13:44:58.429+02:00 level=info req=1 compaction {event} session={sid}|claude-opus-5-5|6451acf4efa6{rest}"


class LoadCaseTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.cases = self.tmp / "cases"
        source = self.cases / "marathon"
        source.mkdir(parents=True)
        (source / "scaffold.sh").write_text("true\n")
        (source / "check.sh").write_text("true\n")
        self.session_case = self.tmp / "session-cases" / "in-parts"
        (self.session_case / "prompts").mkdir(parents=True)

    def write_case(self, config):
        (self.session_case / "case.json").write_text(json.dumps(config))

    def test_prompts_in_file_order_with_scaffold_and_check_from_the_named_case(self):
        self.write_case({"scaffold_from": "marathon", "timeout_seconds": 1200})
        (self.session_case / "prompts" / "02.md").write_text("part two\n")
        (self.session_case / "prompts" / "01.md").write_text("part one\n")
        case = session_run.load_case(self.session_case, self.cases)
        self.assertEqual(case["name"], "in-parts")
        self.assertEqual(case["prompts"], ["part one", "part two"])
        self.assertEqual(case["scaffold"], self.cases / "marathon" / "scaffold.sh")
        self.assertEqual(case["check"], self.cases / "marathon" / "check.sh")
        self.assertEqual(case["timeout_seconds"], 1200)

    def test_a_case_needs_at_least_two_prompts(self):
        self.write_case({"scaffold_from": "marathon"})
        (self.session_case / "prompts" / "01.md").write_text("only one\n")
        with self.assertRaises(ValueError):
            session_run.load_case(self.session_case, self.cases)

    def test_a_missing_source_case_is_refused(self):
        self.write_case({"scaffold_from": "nowhere"})
        for name in ("01.md", "02.md"):
            (self.session_case / "prompts" / name).write_text("x\n")
        with self.assertRaises(FileNotFoundError):
            session_run.load_case(self.session_case, self.cases)


class ClaudeArgsTest(unittest.TestCase):
    def args(self, **kw):
        base = {"session_id": SID, "first": True, "plugin_dirs": ["/stage"], "model": "claude-opus-5-5",
                "tools": ["Bash", "Edit"], "denied_servers": ["github"]}
        return session_run.claude_args("claude", "p", **{**base, **kw})

    def test_first_prompt_names_the_session_and_later_ones_resume_it(self):
        first, later = self.args(first=True), self.args(first=False)
        self.assertEqual(first[:3], ["claude", "-p", "p"])
        self.assertEqual(first[first.index("--session-id") + 1], SID)
        self.assertNotIn("--resume", first)
        self.assertEqual(later[later.index("--resume") + 1], SID)
        self.assertNotIn("--session-id", later)

    def test_user_config_is_kept_out_and_every_plugin_loaded(self):
        args = self.args(plugin_dirs=["/stage", "/context-mode"])
        self.assertEqual(args[args.index("--setting-sources") + 1], "project")
        self.assertEqual([args[i + 1] for i, a in enumerate(args) if a == "--plugin-dir"], ["/stage", "/context-mode"])
        self.assertEqual(json.loads(args[args.index("--settings") + 1]), {"deniedMcpServers": [{"serverName": "github"}]})
        self.assertEqual(args[args.index("--output-format") + 1], "json")
        self.assertEqual(args[args.index("--allowedTools") + 1:], ["Bash", "Edit"])
        self.assertNotIn("--dangerously-skip-permissions", args)
        # Plugin MCP servers must still start, which --strict-mcp-config would prevent.
        self.assertNotIn("--strict-mcp-config", args)


class DeniedServersTest(unittest.TestCase):
    def test_user_servers_and_the_extra_names(self):
        tmp = pathlib.Path(tempfile.mkdtemp()) / ".claude.json"
        tmp.write_text(json.dumps({"mcpServers": {"github": {}, "hindsight": {}}}))
        self.assertEqual(session_run.denied_servers(tmp, extra=("claude-artifacts",)),
                         ["claude-artifacts", "github", "hindsight"])

    def test_no_user_file(self):
        self.assertEqual(session_run.denied_servers(pathlib.Path("/nonexistent.json"), extra=("x",)), ["x"])


class PluginToolsTest(unittest.TestCase):
    def test_grants_each_mcp_server_of_a_plugin_under_its_own_name(self):
        plugin = pathlib.Path(tempfile.mkdtemp())
        (plugin / ".claude-plugin").mkdir()
        (plugin / ".claude-plugin" / "plugin.json").write_text(
            json.dumps({"name": "context-mode", "mcpServers": {"context-mode": {}}}))
        self.assertEqual(session_run.plugin_tools(plugin), ["mcp__plugin_context-mode_context-mode__*"])


class SessionEnvTest(unittest.TestCase):
    def test_memory_off_gateway_set_and_no_inherited_overrides(self):
        base = {"PATH": "/bin", "ANTHROPIC_BASE_URL": "http://elsewhere", "CLAUDE_CONFIG_DIR": "/other"}
        env = session_run.session_env(base, "http://127.0.0.1:7777", data_dir="/data")
        self.assertEqual(env["ANTHROPIC_BASE_URL"], "http://127.0.0.1:7777")
        self.assertEqual(env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"], "1")
        self.assertEqual(env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "1")
        self.assertEqual(env["ENABLE_CLAUDEAI_MCP_SERVERS"], "false")
        self.assertEqual(env["CONTEXT_MODE_DATA_DIR"], "/data")
        self.assertNotIn("CLAUDE_CONFIG_DIR", env)
        self.assertEqual(env["PATH"], "/bin")
        self.assertEqual(base["ANTHROPIC_BASE_URL"], "http://elsewhere")


class BurstEventsTest(unittest.TestCase):
    def test_only_this_sessions_events_in_order(self):
        lines = [log_line("start"), log_line("start", sid=OTHER), "unrelated line",
                 log_line("summary ready", rest=": 472 messages"), log_line("waiting"), log_line("applied")]
        self.assertEqual(session_run.burst_events(lines, SID), ["start", "summary ready", "waiting", "applied"])

    def test_pending_while_a_started_summary_has_no_outcome(self):
        self.assertTrue(session_run.compaction_pending(["start"]))
        self.assertTrue(session_run.compaction_pending(["start", "summary ready", "applied", "start", "waiting"]))
        self.assertFalse(session_run.compaction_pending(["start", "summary ready"]))
        self.assertFalse(session_run.compaction_pending(["start", "failed"]))
        self.assertFalse(session_run.compaction_pending([]))

    def test_counts(self):
        events = ["skipped", "start", "summary ready", "waiting", "applied", "start", "failed"]
        self.assertEqual(session_run.compaction_counts(events),
                         {"started": 2, "ready": 1, "applied": 1, "failed": 1, "skipped": 1})


class BurstCostTest(unittest.TestCase):
    def test_this_sessions_requests_and_summary_calls(self):
        lines = [json.dumps({"session_id": SID, "api_equivalent_usd": 1.0}),
                 json.dumps({"session_id": SID, "api_equivalent_usd": 0.5, "note": "compaction summary"}),
                 json.dumps({"session_id": OTHER, "api_equivalent_usd": 9.0}),
                 "not json"]
        self.assertEqual(session_run.burst_cost(lines, SID),
                         {"requests": 2, "usd": 1.5, "summary_calls": 1, "summary_usd": 0.5})


class SessionCostTest(unittest.TestCase):
    def test_resumed_totals_are_cumulative_so_the_last_is_the_session(self):
        # `claude -p --resume` reports the whole session's cost so far, not the prompt's.
        self.assertEqual(session_run.session_cost([1.43, 3.54, 4.72]), {"total": 4.72, "per_prompt": [1.43, 2.11, 1.18]})

    def test_a_failed_prompt_that_reported_nothing_adds_nothing(self):
        self.assertEqual(session_run.session_cost([1.0, 0]), {"total": 1.0, "per_prompt": [1.0, 0]})

    def test_no_prompts(self):
        self.assertEqual(session_run.session_cost([]), {"total": 0, "per_prompt": []})


class PromptOutcomeTest(unittest.TestCase):
    def test_reads_claude_json_result(self):
        out = json.dumps({"type": "result", "is_error": False, "total_cost_usd": 1.25, "duration_ms": 61000,
                          "num_turns": 30, "session_id": SID, "result": "done"})
        self.assertEqual(session_run.prompt_outcome(out, 0),
                         {"cost_usd": 1.25, "seconds": 61, "turns": 30, "error": None, "session_id": SID})

    def test_unreadable_output_is_an_error(self):
        outcome = session_run.prompt_outcome("boom", 1)
        self.assertEqual(outcome["error"], "exit 1, output not JSON: boom")
        self.assertEqual(outcome["cost_usd"], 0)

    def test_error_result_keeps_its_cost(self):
        out = json.dumps({"is_error": True, "total_cost_usd": 0.5, "result": "API Error: 529"})
        outcome = session_run.prompt_outcome(out, 1)
        self.assertEqual(outcome["error"], "API Error: 529")
        self.assertEqual(outcome["cost_usd"], 0.5)


class OverrideTest(unittest.TestCase):
    def test_set_and_remove_bodies(self):
        url, body, headers = session_run.override_request("http://127.0.0.1:7788", "/w/run-0", 100_000)
        self.assertEqual(url, "http://127.0.0.1:7788/api/compaction/repo")
        self.assertEqual(json.loads(body), {"repo": "/w/run-0", "compact_at_tokens": 100_000})
        self.assertIn("X-Claude-Burst-Admin", headers)
        _, body, _ = session_run.override_request("http://127.0.0.1:7788", "/w/run-0", None)
        self.assertEqual(json.loads(body), {"repo": "/w/run-0", "remove": True})

    def test_workspaces_must_be_outside_temp(self):
        for path in ("/tmp/x", "/private/tmp/x", "/private/var/folders/ab/T/x"):
            with self.assertRaises(ValueError):
                session_run.check_workspace_root(pathlib.Path(path), temp_dirs=("/tmp/", "/private/tmp/", "/private/var/folders/ab/T/"))
        session_run.check_workspace_root(pathlib.Path("/Users/me/.cache/evals"), temp_dirs=("/tmp/",))


if __name__ == "__main__":
    unittest.main()
