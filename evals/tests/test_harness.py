"""Tests for the generated Claude Code tree: what an installed copy needs that the Cursor sources do not carry."""
import json
import pathlib
import re
import unittest

REPO = pathlib.Path(__file__).resolve().parents[2]
TREE = REPO / "harness" / "claude-code"
MODELS = {"opus", "sonnet", "haiku", "fable", "inherit"}
EFFORTS = {"low", "medium", "high", "xhigh", "max"}


def frontmatter(path):
    block = re.match(r"---\n(.*?)\n---\n", path.read_text(), re.S).group(1)
    return dict(line.split(": ", 1) for line in block.splitlines())


class VersionTest(unittest.TestCase):
    def test_no_version_is_pinned_so_installs_follow_commits(self):
        for name in ("plugin.json", ".claude-plugin/plugin.json"):
            self.assertNotIn("version", json.loads((TREE / name).read_text()), name)
        marketplace = json.loads((REPO / ".claude-plugin" / "marketplace.json").read_text())
        for entry in marketplace["plugins"]:
            self.assertNotIn("version", entry)


class AgentTest(unittest.TestCase):
    def test_every_agent_names_a_model_and_effort_claude_code_accepts(self):
        for path in sorted((TREE / "agents").glob("*.md")):
            fields = frontmatter(path)
            self.assertIn(fields.get("model", "inherit"), MODELS, path.name)
            self.assertIn(fields.get("effort", "high"), EFFORTS, path.name)

    def test_poteto_agent_keeps_the_family_and_effort_of_its_source_slug(self):
        family, effort = re.match(r"claude-([a-z]+)-[\d-]+-([a-z]+)", frontmatter(REPO / "agents" / "poteto-agent.md")["model"]).groups()
        fields = frontmatter(TREE / "agents" / "poteto-agent.md")
        self.assertEqual((fields["model"], fields["effort"]), (family, effort))
        self.assertNotIn("is_background", fields)

    def test_poteto_agent_finds_its_skill_in_the_installed_copy(self):
        text = (TREE / "agents" / "poteto-agent.md").read_text()
        self.assertIn("${CLAUDE_PLUGIN_ROOT}/skills/poteto-mode/SKILL.md", text)
        self.assertNotIn(".cursor", text)


if __name__ == "__main__":
    unittest.main()
