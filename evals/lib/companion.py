"""Stage a second Claude Code plugin, a companion such as context-mode, inside an arm's staged plugin.

`claude plugin eval` loads one plugin per run, so the companion rides inside the arm's plugin. Its files go to
`<stage>/companions/<name>`, and its hooks and MCP servers join the stage's manifest with their
`${CLAUDE_PLUGIN_ROOT}` paths moved under that folder. Claude Code names a plugin's MCP tools
`mcp__plugin_<plugin>_<server>__<tool>`, so the companion's own references to its tool names are renamed to the
host plugin's prefix. Nothing else in its code changes. Skills inside the companion folder do not load.
Its hooks and real MCP servers share the sandbox's HOME, so a companion that keeps state there sees one store.
"""
import json
import pathlib
import shutil

ROOT_VAR = "${CLAUDE_PLUGIN_ROOT}"
MANIFEST = pathlib.Path(".claude-plugin") / "plugin.json"
COMPANIONS = "companions"
MERGED_HOOKS = "hooks.json"
TEXT_SUFFIXES = {".mjs", ".js", ".cjs", ".json", ".md"}


def tool_prefix(plugin, server):
    return f"mcp__plugin_{plugin}_{server}__"


def read_json(path):
    return json.loads(pathlib.Path(path).read_text())


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")


def relocate(data, folder):
    """`data` with every `${CLAUDE_PLUGIN_ROOT}` pointing at `folder` inside the plugin root."""
    return json.loads(json.dumps(data).replace(ROOT_VAR, f"{ROOT_VAR}/{folder}"))


def rename_in_tree(root, renames):
    """Apply `renames` (old text to new) to every text file under `root`."""
    for path in root.rglob("*"):
        if not path.is_file() or path.suffix not in TEXT_SUFFIXES:
            continue
        text = path.read_text(errors="surrogateescape")
        renamed = text
        for old, new in renames.items():
            renamed = renamed.replace(old, new)
        if renamed != text:
            path.write_text(renamed, errors="surrogateescape")


def plugin_name(plugin_dir):
    return read_json(pathlib.Path(plugin_dir) / MANIFEST)["name"]


def load_hooks(plugin_dir, manifest):
    hooks = manifest.get("hooks")
    if hooks is None or isinstance(hooks, dict):
        return hooks
    return read_json(plugin_dir / hooks)


def add_companion(stage, source, *, host):
    """Copy the plugin at `source` into `stage` and merge its hooks and MCP servers into the stage's manifest.

    Returns the companion's name, version and the tool grants its MCP servers need.
    Raises ValueError when the host already declares hooks or MCP servers, since merging them is not supported.
    """
    stage, source = pathlib.Path(stage), pathlib.Path(source)
    host_manifest = read_json(stage / MANIFEST)
    if "hooks" in host_manifest or "mcpServers" in host_manifest:
        raise ValueError(f"{host} already declares hooks or MCP servers; merging a companion into them is not supported")
    manifest = read_json(source / MANIFEST)
    name, servers = manifest["name"], manifest.get("mcpServers", {})
    folder = f"{COMPANIONS}/{name}"
    dest = stage / folder
    shutil.copytree(source, dest, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    rename_in_tree(dest, {tool_prefix(name, s): tool_prefix(host, s) for s in servers})
    merged = {**host_manifest, "mcpServers": relocate(servers, folder)}
    hooks = load_hooks(dest, manifest)
    if hooks is not None:
        write_json(stage / COMPANIONS / MERGED_HOOKS, relocate(hooks, folder))
        merged = {**merged, "hooks": f"./{COMPANIONS}/{MERGED_HOOKS}"}
    write_json(stage / MANIFEST, merged)
    return {"name": name, "version": manifest.get("version"), "tools": [f"{tool_prefix(host, s)}*" for s in servers]}

