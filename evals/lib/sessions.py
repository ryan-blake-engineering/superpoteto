"""Context and cost figures for real Claude Code sessions, read from their transcripts.

Claude Code keeps one transcript per session at `~/.claude/projects/<project>/<session>.jsonl`, with subagents in
`<session>/subagents/`. Assistant rows carry the usage the API returned, so the context they show is what was
actually sent: after Claude Code's own compactions (`compact_boundary` rows) and after any gateway that shortens
requests, such as Claude Burst. A gateway's swap shows up as a large drop in context with no boundary before it.
"""
import datetime
import pathlib
import re
import statistics
from collections import defaultdict

from metrics import CONTEXT_FIELDS, parse_trace

POTETO_COMMAND = re.compile(r"<command-name>/(?:(\w[\w-]*):)?poteto-mode</command-name>")
# run_session_eval.py works under ~/.cache/superpoteto-evals. Claude Code names a project folder after its path.
EVAL_PROJECT = "-cache-superpoteto-evals"
# A drop this large between two calls, with no compaction boundary between them, was shortened outside Claude Code.
SWAP_MIN_TOKENS = 50_000
SWAP_MIN_FRACTION = 0.5


def transcripts(root):
    """Every real session transcript under a Claude Code projects folder, oldest first. Subagent files and eval runs are left out."""
    paths = (p for p in pathlib.Path(root).glob("*/*.jsonl") if EVAL_PROJECT not in p.parent.name)
    return sorted(paths, key=lambda p: p.stat().st_mtime)


def load(path):
    with open(path, errors="replace") as fh:
        return parse_trace(fh)


def _text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(block.get("text", "") for block in content if isinstance(block, dict))
    return ""


def plugin(rows):
    """`superpoteto` or `pstack` when the session ran that plugin's poteto-mode, else `none`."""
    for row in rows:
        if row.get("type") != "user":
            continue
        match = POTETO_COMMAND.search(_text((row.get("message") or {}).get("content")))
        if match:
            return match.group(1) or "poteto-mode"
    return "none"


def _context(usage):
    return sum(usage.get(field, 0) or 0 for field in CONTEXT_FIELDS)


def _main_calls(rows):
    """Main-thread model calls in order, each once, interleaved with compaction boundaries as None."""
    seen = set()
    events = []
    for row in rows:
        if row.get("type") == "system" and row.get("subtype") == "compact_boundary":
            events.append(None)
            continue
        message = row.get("message") or {}
        if row.get("type") != "assistant" or row.get("isSidechain") or not message.get("usage"):
            continue
        if message.get("id") in seen:
            continue
        seen.add(message.get("id"))
        context = _context(message["usage"])
        if not context:
            continue  # a synthetic message, such as an API error, that sent nothing
        events.append({"context": context, "model": message.get("model"), "requested": row.get("requestedModel")})
    return events


def _unexplained_drops(events):
    drops = 0
    previous = None
    for event in events:
        if event is None:
            previous = None
            continue
        if previous is not None:
            fall = previous - event["context"]
            if fall >= SWAP_MIN_TOKENS and event["context"] < previous * SWAP_MIN_FRACTION:
                drops += 1
        previous = event["context"]
    return drops


def _hours(rows):
    stamps = sorted(r["timestamp"] for r in rows if isinstance(r.get("timestamp"), str))
    if len(stamps) < 2:
        return None, (stamps[0] if stamps else None)
    parse = lambda s: datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))  # noqa: E731
    return round((parse(stamps[-1]) - parse(stamps[0])).total_seconds() / 3600, 2), stamps[0]


def summarize(rows):
    """All figures for one session, as a plain dict."""
    events = _main_calls(rows)
    calls = [e for e in events if e is not None]
    contexts = [c["context"] for c in calls]
    boundaries = [r.get("compactMetadata") or {} for r in rows
                  if r.get("type") == "system" and r.get("subtype") == "compact_boundary"]
    models = defaultdict(int)
    for c in calls:
        if c["model"]:
            models[c["model"]] += 1
    costs = [r.get("totalCostUSD") for r in rows if r.get("type") == "cost-state" and r.get("totalCostUSD") is not None]
    hours, started = _hours(rows)
    cwd = next((r["cwd"] for r in rows if r.get("cwd")), None)
    version = next((r["version"] for r in rows if r.get("version")), None)
    return {
        "plugin": plugin(rows),
        "project": pathlib.Path(cwd).name if cwd else None,
        "started": started,
        "hours": hours,
        "claude_version": version,
        "calls": len(calls),
        "peak_context": max(contexts, default=0),
        "median_context": statistics.median(contexts) if contexts else None,
        "compactions": len(boundaries),
        "compaction_pre_tokens": [b.get("preTokens") for b in boundaries],
        "unexplained_drops": _unexplained_drops(events),
        "model_mismatches": sum(1 for c in calls if c["model"] and c["requested"] and c["model"] != c["requested"]),
        "models": dict(sorted(models.items())),
        "cost_usd": costs[-1] if costs else None,
    }


def _median(values):
    present = [v for v in values if v is not None]
    return statistics.median(present) if present else None


def rollup(rows):
    """Per-plugin medians over sessions."""
    groups = defaultdict(list)
    for row in rows:
        groups[row["plugin"]].append(row)
    return {
        name: {
            "sessions": len(group),
            "median_calls": _median(r["calls"] for r in group),
            "median_peak_context": _median(r["peak_context"] for r in group),
            "compactions_per_session": _median(r["compactions"] for r in group),
            "median_cost_per_call": _median(r["cost_usd"] / r["calls"] if r.get("cost_usd") is not None and r["calls"] else None
                                            for r in group),
        }
        for name, group in sorted(groups.items())
    }
