import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "lib"))

import companion  # noqa: E402

HOOKS = {"hooks": {"PreToolUse": [{
    "matcher": "^(Bash|mcp__plugin_cm_cm__ctx_.*)$",
    "hooks": [{"type": "command", "command": 'node "${CLAUDE_PLUGIN_ROOT}/hook.mjs" --agent claude-code'}],
}]}}
MANIFEST = {
    "name": "cm", "version": "2.2.20", "hooks": "./hooks/claude-code.json",
    "mcpServers": {"cm": {"command": "node", "args": ["${CLAUDE_PLUGIN_ROOT}/server.mjs"]}},
}


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data))


def make_companion(root):
    write_json(root / ".claude-plugin" / "plugin.json", MANIFEST)
    write_json(root / "hooks" / "claude-code.json", HOOKS)
    (root / "hook.mjs").write_text('const deny = "use mcp__plugin_cm_cm__ctx_execute";\n')
    (root / ".git").mkdir()
    return root


def make_stage(root, extra=None):
    write_json(root / ".claude-plugin" / "plugin.json", {"name": "host", "version": "0.1.0", **(extra or {})})
    return root


class AddCompanionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.source = make_companion(self.tmp / "source")
        self.stage = make_stage(self.tmp / "stage")

    def manifest(self):
        return json.loads((self.stage / ".claude-plugin" / "plugin.json").read_text())

    def test_copies_the_companion_under_companions_without_git(self):
        companion.add_companion(self.stage, self.source, host="host")
        self.assertTrue((self.stage / "companions" / "cm" / "hook.mjs").exists())
        self.assertFalse((self.stage / "companions" / "cm" / ".git").exists())

    def test_moves_hook_and_server_paths_under_the_companion_folder(self):
        companion.add_companion(self.stage, self.source, host="host")
        manifest = self.manifest()
        hooks = json.loads((self.stage / manifest["hooks"]).read_text())
        command = hooks["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
        self.assertIn('"${CLAUDE_PLUGIN_ROOT}/companions/cm/hook.mjs"', command)
        self.assertEqual(manifest["mcpServers"]["cm"]["args"], ["${CLAUDE_PLUGIN_ROOT}/companions/cm/server.mjs"])

    def test_renames_tool_prefix_to_the_host_plugin_in_code_and_matchers(self):
        companion.add_companion(self.stage, self.source, host="host")
        code = (self.stage / "companions" / "cm" / "hook.mjs").read_text()
        self.assertIn("mcp__plugin_host_cm__ctx_execute", code)
        self.assertNotIn("mcp__plugin_cm_cm__", code)
        hooks = json.loads((self.stage / self.manifest()["hooks"]).read_text())
        self.assertEqual(hooks["hooks"]["PreToolUse"][0]["matcher"], "^(Bash|mcp__plugin_host_cm__ctx_.*)$")

    def test_keeps_the_host_manifest_fields(self):
        companion.add_companion(self.stage, self.source, host="host")
        self.assertEqual(self.manifest()["name"], "host")

    def test_reports_name_version_and_tool_grants(self):
        info = companion.add_companion(self.stage, self.source, host="host")
        self.assertEqual(info, {"name": "cm", "version": "2.2.20", "tools": ["mcp__plugin_host_cm__*"]})

    def test_leaves_the_source_untouched(self):
        companion.add_companion(self.stage, self.source, host="host")
        self.assertIn("mcp__plugin_cm_cm__", (self.source / "hook.mjs").read_text())

    def test_refuses_a_host_that_already_has_hooks(self):
        stage = make_stage(self.tmp / "hooked", {"hooks": "./hooks.json"})
        with self.assertRaises(ValueError):
            companion.add_companion(stage, self.source, host="host")


if __name__ == "__main__":
    unittest.main()
