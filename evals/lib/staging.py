"""Build one arm's eval folder, and find what each run left behind.

`claude plugin eval` loads the plugin at its target path and reads cases from
`<target>/evals/`. Every arm (SuperPoteto, upstream pstack) gets its own folder:
the arm's packaged Claude Code plugin plus the shared cases, with each prompt's
`/superpoteto:` slash prefix pointed at that arm's plugin name.
"""
import pathlib
import re
import shutil

SOURCE_PLUGIN = "superpoteto"
SLASH_PREFIX = re.compile(rf"(?m)(^|\s)/{SOURCE_PLUGIN}:")
KEPT_PREFIX = "e-"


def rewrite_prompt(text, plugin_name):
    """Point `/superpoteto:<skill>` slash commands at `plugin_name`."""
    return SLASH_PREFIX.sub(lambda m: f"{m.group(1)}/{plugin_name}:", text)


def stage_arm(plugin_tree, cases_dir, dest, *, plugin_name):
    """Copy `plugin_tree` to `dest` and the cases to `dest/evals`, rewriting prompts.

    Raises FileExistsError if `dest` exists, so a stale stage is never reused.
    """
    dest = pathlib.Path(dest)
    if dest.exists():
        raise FileExistsError(f"stage folder already exists: {dest}")
    shutil.copytree(plugin_tree, dest, symlinks=True)
    shutil.copytree(cases_dir, dest / "evals", symlinks=True)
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
