"""Tests for evals/lib/staging.py: building one arm's eval folder and finding run workspaces."""
import os
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import staging  # noqa: E402


class RewritePromptTest(unittest.TestCase):
    def test_points_slash_commands_at_the_arm_plugin(self):
        text = "---\nruns: 3\n---\n/superpoteto:poteto-mode fix the bug\n"
        self.assertEqual(staging.rewrite_prompt(text, "pstack"), "---\nruns: 3\n---\n/pstack:poteto-mode fix the bug\n")

    def test_leaves_superpoteto_arm_unchanged(self):
        text = "/superpoteto:poteto-mode fix the bug"
        self.assertEqual(staging.rewrite_prompt(text, "superpoteto"), text)

    def test_only_rewrites_slash_command_prefixes(self):
        text = "see https://github.com/ryan-blake-engineering/superpoteto for details"
        self.assertEqual(staging.rewrite_prompt(text, "pstack"), text)

    def test_bare_arm_drops_the_slash_command_and_keeps_the_task(self):
        text = "---\nruns: 3\n---\n/superpoteto:poteto-mode fix the bug\n"
        self.assertEqual(staging.rewrite_prompt(text, staging.BARE_ARM), "---\nruns: 3\n---\nfix the bug\n")


class BarePluginTest(unittest.TestCase):
    def test_writes_a_manifest_with_no_skills_or_agents(self):
        dest = pathlib.Path(tempfile.mkdtemp()) / "bare"
        tree = staging.bare_plugin(dest)
        self.assertEqual(sorted(p.relative_to(tree).as_posix() for p in tree.rglob("*") if p.is_file()),
                         [".claude-plugin/plugin.json"])
        self.assertIn('"name": "bare"', (tree / ".claude-plugin" / "plugin.json").read_text())


class StageArmTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        plugin = self.tmp / "plugin"
        (plugin / ".claude-plugin").mkdir(parents=True)
        (plugin / ".claude-plugin" / "plugin.json").write_text('{"name": "pstack"}')
        case = self.tmp / "cases" / "bugfix-x"
        (case / "graders").mkdir(parents=True)
        (case / "prompt.md").write_text("/superpoteto:poteto-mode go\n")
        (case / "graders" / "g.md").write_text("---\ntype: regex\n---\n")
        (case / "scaffold.sh").write_text("#!/bin/sh\n")
        (case / "scaffold.sh").chmod(0o755)
        self.plugin, self.cases = plugin, self.tmp / "cases"

    def test_copies_plugin_and_cases_with_rewritten_prompts(self):
        dest = staging.stage_arm(self.plugin, self.cases, self.tmp / "stage", plugin_name="pstack")
        self.assertTrue((dest / ".claude-plugin" / "plugin.json").is_file())
        self.assertEqual((dest / "evals" / "bugfix-x" / "prompt.md").read_text(), "/pstack:poteto-mode go\n")
        self.assertTrue((dest / "evals" / "bugfix-x" / "graders" / "g.md").is_file())

    def test_leaves_hidden_checks_and_answer_keys_out_of_the_stage(self):
        case = self.cases / "bugfix-x"
        (case / "check.sh").write_text("#!/bin/sh\n")
        (case / "answer-key.md").write_text("decisions\n")
        dest = staging.stage_arm(self.plugin, self.cases, self.tmp / "stage", plugin_name="pstack")
        self.assertFalse((dest / "evals" / "bugfix-x" / "check.sh").exists())
        self.assertFalse((dest / "evals" / "bugfix-x" / "answer-key.md").exists())
        self.assertTrue((dest / "evals" / "bugfix-x" / "scaffold.sh").exists())

    def test_keeps_scaffold_scripts_executable(self):
        dest = staging.stage_arm(self.plugin, self.cases, self.tmp / "stage", plugin_name="pstack")
        self.assertTrue((dest / "evals" / "bugfix-x" / "scaffold.sh").stat().st_mode & 0o111)

    def test_refuses_to_reuse_an_existing_stage(self):
        staging.stage_arm(self.plugin, self.cases, self.tmp / "stage", plugin_name="pstack")
        with self.assertRaises(FileExistsError):
            staging.stage_arm(self.plugin, self.cases, self.tmp / "stage", plugin_name="pstack")


class WorkspaceFromTraceTest(unittest.TestCase):
    def test_workspace_sits_beside_the_trace_in_the_kept_folder(self):
        trace = pathlib.Path("/private/tmp/e-abc123/out/trace.jsonl")
        self.assertEqual(staging.kept_root(trace), pathlib.Path("/private/tmp/e-abc123"))
        self.assertEqual(staging.workspace_dir(trace), pathlib.Path("/private/tmp/e-abc123/sealed/home/cwd"))

    def test_rejects_a_trace_outside_a_kept_folder(self):
        with self.assertRaises(ValueError):
            staging.kept_root(pathlib.Path("/tmp/somewhere/trace.jsonl"))


class GitShimTest(unittest.TestCase):
    def setUp(self):
        self.stage = pathlib.Path(tempfile.mkdtemp()) / "superpoteto"
        self.stage.mkdir()

    def test_writes_an_executable_wrapper_that_execs_the_given_git(self):
        bin_dir = staging.add_git_shim(self.stage, "/opt/homebrew/bin/git")
        shim = bin_dir / "git"
        self.assertEqual(bin_dir, self.stage / staging.SHIM_DIR)
        self.assertTrue(os.access(shim, os.X_OK))
        self.assertIn('exec /opt/homebrew/bin/git "$@"', shim.read_text())

    def test_refuses_a_relative_git_path(self):
        with self.assertRaises(ValueError):
            staging.add_git_shim(self.stage, "git")


class StandaloneGitTest(unittest.TestCase):
    def test_first_existing_candidate_wins(self):
        tmp = pathlib.Path(tempfile.mkdtemp())
        present = tmp / "git"
        present.write_text("")
        self.assertEqual(staging.standalone_git([str(tmp / "missing"), str(present)]), str(present))

    def test_none_when_no_candidate_exists(self):
        self.assertIsNone(staging.standalone_git(["/nonexistent/git"]))


if __name__ == "__main__":
    unittest.main()
