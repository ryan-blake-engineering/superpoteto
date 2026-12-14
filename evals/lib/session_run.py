"""Multi-prompt eval sessions, for measuring a gateway such as Claude Burst that compacts between prompts.

`claude plugin eval` sends one prompt per run, and Burst swaps a summary in only at a prompt the user typed, so its
compaction never acts on a plugin eval run. A session case instead sends its prompts one after another into one
Claude Code session (`claude -p`, then `claude -p --resume`). Runs use the normal config folder, because Burst finds a
session's repository from its transcript in `~/.claude/projects`, but keep the user's settings, MCP servers,
claude.ai connectors and CLAUDE.md files out. A companion plugin loads as itself, with its own `--plugin-dir`, the way
a native install does. Each workspace sits at a fixed path outside the temp folders, which Burst treats as having no
repository, so a per-repository override can set where Burst compacts it.
"""
import json
import pathlib
import re

CASE_FILE = "case.json"
PROMPTS = "prompts"
DEFAULT_TIMEOUT_SECONDS = 3600
BURST_ADMIN_HEADER = "X-Claude-Burst-Admin"
BURST_EVENT = re.compile(
    r"compaction (start|summary ready|failed|cancelled|applied|dropped|skipped|kept|waiting) session=([0-9a-f-]{36})\|")
# Events that end a started summary, one way or another.
SUMMARY_OUTCOMES = {"summary ready", "failed", "cancelled", "dropped"}
COUNTED = {"start": "started", "summary ready": "ready", "applied": "applied", "failed": "failed", "skipped": "skipped"}
# Burst's metrics.jsonl notes its own summary calls this way (internal/metrics/compaction.go, NoteSummary).
SUMMARY_NOTE = "compaction summary"
# Variables a run must not inherit: another config folder would hide the transcript from Burst.
DROPPED_ENV = ("CLAUDE_CONFIG_DIR",)


def load_case(case_dir, cases_dir):
    """A session case: its prompts in file-name order, and the scaffold and check of the plugin-eval case it reuses."""
    case_dir, cases_dir = pathlib.Path(case_dir), pathlib.Path(cases_dir)
    config = json.loads((case_dir / CASE_FILE).read_text())
    prompts = [p.read_text().strip() for p in sorted((case_dir / PROMPTS).glob("*.md"))]
    if len(prompts) < 2:
        raise ValueError(f"{case_dir.name}: a session case needs at least two prompts in {PROMPTS}/")
    source = cases_dir / config["scaffold_from"]
    scaffold, check = source / "scaffold.sh", source / "check.sh"
    for path in (scaffold, check):
        if not path.exists():
            raise FileNotFoundError(f"{case_dir.name}: {path} not found")
    return {"name": case_dir.name, "prompts": prompts, "scaffold": scaffold, "check": check,
            "timeout_seconds": config.get("timeout_seconds", DEFAULT_TIMEOUT_SECONDS)}


def claude_args(claude, prompt, *, session_id, first, plugin_dirs, model, tools, denied_servers):
    """The `claude -p` command for one prompt of a session, with only the given plugins loaded.

    `--strict-mcp-config` would also stop plugins' own MCP servers, so the user's servers are denied by name instead.
    """
    session = ["--session-id", session_id] if first else ["--resume", session_id]
    plugins = [arg for path in plugin_dirs for arg in ("--plugin-dir", str(path))]
    settings = json.dumps({"deniedMcpServers": [{"serverName": name} for name in denied_servers]})
    return [str(claude), "-p", prompt, *session, "--model", model, "--output-format", "json",
            "--setting-sources", "project", "--settings", settings, *plugins, "--allowedTools", *tools]


def denied_servers(claude_json, extra):
    """The user's own MCP servers, from `~/.claude.json`, plus `extra` names, sorted."""
    try:
        servers = json.loads(pathlib.Path(claude_json).read_text()).get("mcpServers") or {}
    except FileNotFoundError:
        servers = {}
    return sorted({*servers, *extra})


def plugin_tools(plugin_dir):
    """Tool grants for a plugin's MCP servers, under the names Claude Code gives them."""
    manifest = json.loads((pathlib.Path(plugin_dir) / ".claude-plugin" / "plugin.json").read_text())
    return [f"mcp__plugin_{manifest['name']}_{server}__*" for server in manifest.get("mcpServers", {})]


def session_env(base, base_url, *, data_dir):
    """Environment for a run: through the gateway at `base_url`, with no CLAUDE.md, auto memory or claude.ai
    connectors loaded.

    `data_dir` holds a companion's state, such as context-mode's index, so nothing lands in the user's home.
    """
    kept = {k: v for k, v in base.items() if k not in DROPPED_ENV}
    return {**kept, "ANTHROPIC_BASE_URL": base_url, "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
            "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
            "CONTEXT_MODE_DATA_DIR": str(data_dir)}


def burst_events(lines, session_id):
    """Burst's compaction events for one session, in log order."""
    events = []
    for line in lines:
        match = BURST_EVENT.search(line)
        if match and match.group(2) == session_id:
            events.append(match.group(1))
    return events


def compaction_pending(events):
    """True while the latest summary Burst started has not yet come out ready, failed or been dropped."""
    for event in reversed(events):
        if event in SUMMARY_OUTCOMES:
            return False
        if event == "start":
            return True
    return False


def compaction_counts(events):
    counts = {name: 0 for name in COUNTED.values()}
    for event in events:
        if event in COUNTED:
            counts[COUNTED[event]] += 1
    return counts


def session_cost(reported):
    """The session's cost and each prompt's share, from what each `claude -p` call reported.

    A resumed session reports its running total (checked 2026-12-14 with Claude Code 2.1.345: the last prompt's
    figure matched Claude Burst's metered total for the session), so each prompt's share is the rise. A prompt
    that reported nothing (0) adds nothing.
    """
    total, shares = 0, []
    for value in reported:
        share = round(value - total, 4) if value else 0
        shares.append(share)
        total = max(total, value or 0)
    return {"total": total, "per_prompt": shares}


def burst_cost(lines, session_id):
    """What Burst metered for one session (its metrics.jsonl), including its own summary calls, which Claude Code's
    cost total leaves out."""
    totals = {"requests": 0, "usd": 0.0, "summary_calls": 0, "summary_usd": 0.0}
    for line in lines:
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("session_id") != session_id:
            continue
        usd = row.get("api_equivalent_usd") or 0
        totals["requests"] += 1
        totals["usd"] += usd
        if str(row.get("note", "")).startswith(SUMMARY_NOTE):
            totals["summary_calls"] += 1
            totals["summary_usd"] += usd
    return {**totals, "usd": round(totals["usd"], 4), "summary_usd": round(totals["summary_usd"], 4)}


def prompt_outcome(stdout, returncode):
    """Cost, time, turns and any error of one `claude -p --output-format json` call."""
    try:
        data = json.loads(stdout)
    except ValueError:
        return {"cost_usd": 0, "seconds": None, "turns": None, "session_id": None,
                "error": f"exit {returncode}, output not JSON: {stdout.strip()[:200]}"}
    error = (data.get("result") or f"exit {returncode}") if data.get("is_error") else None
    duration = data.get("duration_ms")
    return {"cost_usd": data.get("total_cost_usd") or 0, "seconds": round(duration / 1000) if duration else None,
            "turns": data.get("num_turns"), "error": error, "session_id": data.get("session_id")}


def override_request(admin_url, repo, compact_at):
    """URL, body and headers that set (or with `compact_at` None, remove) Burst's Compact at for one repository."""
    body = {"repo": str(repo), "compact_at_tokens": compact_at} if compact_at else {"repo": str(repo), "remove": True}
    headers = {"Content-Type": "application/json", BURST_ADMIN_HEADER: "superpoteto-evals"}
    return f"{admin_url}/api/compaction/repo", json.dumps(body).encode(), headers


def check_workspace_root(root, temp_dirs):
    """Refuse a workspace root under a temp folder: Burst gives those sessions no repository, so no override."""
    text = str(root).rstrip("/") + "/"
    for temp in temp_dirs:
        if text.startswith(temp):
            raise ValueError(f"workspace root {root} is under {temp}; Burst treats it as having no repository")
