"""Build one arm's eval folder, and find what each run left behind.

`claude plugin eval` loads the plugin at its target path and reads cases from
`<target>/evals/`. Every arm (SuperPoteto, upstream pstack) gets its own folder:
the arm's packaged Claude Code plugin plus the shared cases, with each prompt's
`/superpoteto:` slash prefix pointed at that arm's plugin name.
"""
import json
import pathlib
import re
import shutil

SOURCE_PLUGIN = "superpoteto"
SLASH_PREFIX = re.compile(rf"(?m)(^|\s)/{SOURCE_PLUGIN}:")
SLASH_COMMAND = re.compile(rf"(?m)(^|\s)/{SOURCE_PLUGIN}:[a-z0-9-]+[ \t]*")
# The no-plugin arm: Claude Code with an empty plugin and the task without the slash command.
BARE_ARM = "bare"
KEPT_PREFIX = "e-"
SHIM_DIR = ".eval-bin"
# The agent can read the staged plugin folder, so files that would give the task away stay out of it.
# The runner runs check.sh from the source cases folder.
HIDDEN_CASE_FILES = ("check.sh", "answer-key.md")
# On macOS /usr/bin/git needs the Command Line Tools, which the eval sandbox blocks.
STANDALONE_GIT_CANDIDATES = ("/opt/homebrew/bin/git", "/usr/local/bin/git")


def rewrite_prompt(text, plugin_name):
    """Point `/superpoteto:<skill>` slash commands at `plugin_name`, or drop them for the bare arm."""
    if plugin_name == BARE_ARM:
        return SLASH_COMMAND.sub(lambda m: m.group(1), text)
    return SLASH_PREFIX.sub(lambda m: f"{m.group(1)}/{plugin_name}:", text)


def bare_plugin(dest):
    """An empty plugin, so `claude plugin eval` runs Claude Code with no skills or agents added."""
    dest = pathlib.Path(dest)
    (dest / ".claude-plugin").mkdir(parents=True)
    manifest = {"name": BARE_ARM, "version": "0.0.0", "description": "No skills or agents: the no-plugin eval arm."}
    (dest / ".claude-plugin" / "plugin.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return dest


def stage_arm(plugin_tree, cases_dir, dest, *, plugin_name):
    """Copy `plugin_tree` to `dest` and the cases to `dest/evals`, rewriting prompts.

    Hidden checks and answer keys are left out, since the agent can read the stage.

    Raises FileExistsError if `dest` exists, so a stale stage is never reused.
    """
    dest = pathlib.Path(dest)
    if dest.exists():
        raise FileExistsError(f"stage folder already exists: {dest}")
    shutil.copytree(plugin_tree, dest, symlinks=True)
    shutil.copytree(cases_dir, dest / "evals", symlinks=True, ignore=shutil.ignore_patterns(*HIDDEN_CASE_FILES))
    for prompt in (dest / "evals").glob("*/prompt.md"):
        prompt.write_text(rewrite_prompt(prompt.read_text(), plugin_name))
    return dest


def kept_root(trace_path):
    """The kept run folder (`.../e-XXXX`) that holds `out/trace.jsonl`."""
    trace_path = pathlib.Path(trace_path)
    root = trace_path.parent.parent
    if trace_path.parent.name != "out" or not root.name.startswith(KEPT_PREFIX):
        raise ValueError(f"not a kept eval trace: {trace_path}")
    return root


def workspace_dir(trace_path):
    """The run's working folder, where its scaffold and the agent wrote files."""
    return kept_root(trace_path) / "sealed" / "home" / "cwd"


def standalone_git(candidates=STANDALONE_GIT_CANDIDATES):
    """The first git binary in `candidates` that exists, or None."""
    return next((c for c in candidates if pathlib.Path(c).exists()), None)


def add_git_shim(stage, git_path):
    """Put a `git` wrapper that execs `git_path` in `<stage>/.eval-bin`, and return that folder.

    The eval sandbox lets Bash run Homebrew's git, but not read the Cellar file its symlink
    points to, so zsh's PATH lookup skips it and lands on /usr/bin/git, which fails. The
    staged plugin folder is readable inside the sandbox, so a plain script there is found.
    """
    if not pathlib.PurePath(git_path).is_absolute():
        raise ValueError(f"git path must be absolute: {git_path}")
    bin_dir = pathlib.Path(stage) / SHIM_DIR
    bin_dir.mkdir()
    shim = bin_dir / "git"
    shim.write_text(f'#!/bin/sh\nexec {git_path} "$@"\n')
    shim.chmod(0o755)
    return bin_dir
