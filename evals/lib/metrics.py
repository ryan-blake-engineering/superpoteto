"""Context and token figures for one `claude plugin eval` run, read from its trace.jsonl.

The trace is Claude Code's stream-json output. Assistant rows carry per-call usage;
rows with a `parent_tool_use_id` belong to a subagent, so the main thread's context
is measured from rows without one. The final `result` row carries billed totals.
"""
import json
from collections import defaultdict

CONTEXT_FIELDS = ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")
EDIT_TOOLS = frozenset({"Edit", "Write", "NotebookEdit"})


def parse_trace(lines):
    """Parse JSONL lines into rows, skipping blank or malformed lines."""
    rows = []
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return rows


def _is_main_thread(row):
    return not row.get("parent_tool_use_id")


def _main_assistant_rows(rows):
    return [r for r in rows if r.get("type") == "assistant" and _is_main_thread(r)]


def _context(usage):
    return sum(usage.get(field, 0) or 0 for field in CONTEXT_FIELDS)


def _contexts(rows):
    return [_context((r.get("message") or {}).get("usage") or {}) for r in _main_assistant_rows(rows)]


def peak_context(rows):
    """Largest context sent on any main-thread model call, in tokens."""
    return max(_contexts(rows), default=0)


def final_context(rows):
    """Context sent on the last main-thread model call, in tokens."""
    contexts = _contexts(rows)
    return contexts[-1] if contexts else 0


def main_thread_calls(rows):
    """Number of distinct main-thread model calls (streamed duplicates share a message id)."""
    return len({(r.get("message") or {}).get("id") for r in _main_assistant_rows(rows)})


def compactions(rows):
    """Number of times Claude Code compacted the conversation."""
    return sum(1 for r in rows if r.get("type") == "system" and r.get("subtype") == "compact_boundary")


def compaction_pre_tokens(rows):
    """Context size each compaction started from, in order; None where the trace doesn't say."""
    return [(r.get("compact_metadata") or {}).get("pre_tokens")
            for r in rows if r.get("type") == "system" and r.get("subtype") == "compact_boundary"]


def _tool_names(rows):
    names = {}
    for row in _main_assistant_rows(rows):
        for block in (row.get("message") or {}).get("content") or []:
            if isinstance(block, dict) and block.get("type") == "tool_use":
                names[block.get("id")] = block.get("name", "?")
    return names


def _result_chars(content):
    if isinstance(content, str):
        return len(content)
    if isinstance(content, list):
        return sum(len(part.get("text", "")) for part in content if isinstance(part, dict))
    return 0


def tool_output_chars(rows):
    """Characters of tool output that reached the main thread, by tool name."""
    names = _tool_names(rows)
    totals = defaultdict(int)
    for row in rows:
        if row.get("type") != "user" or not _is_main_thread(row):
            continue
        for block in (row.get("message") or {}).get("content") or []:
            if isinstance(block, dict) and block.get("type") == "tool_result" and block.get("tool_use_id") in names:
                totals[names[block["tool_use_id"]]] += _result_chars(block.get("content"))
    return dict(totals)


def context_before_first_edit(rows):
    """Context of the first main-thread call that edits a file, or None if none did.

    For resume tasks, this is what it cost to get back up to speed. Edits made through
    Bash (sed, heredocs) are not seen.
    """
    for row in _main_assistant_rows(rows):
        message = row.get("message") or {}
        blocks = message.get("content") or []
        if any(isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") in EDIT_TOOLS for b in blocks):
            return _context(message.get("usage") or {})
    return None


def _final_result(rows):
    return next((r for r in reversed(rows) if r.get("type") == "result"), {})


def abandoned_subagents(rows):
    """Subagents killed because the session ended while they still ran.

    In a non-interactive run, a main agent that delegates to a background subagent and then
    ends its turn ends the session, and the unfinished work is lost.
    """
    killed = (_final_result(rows).get("subagent_stats") or {}).get("killed") or {}
    return killed.get("system", 0) or 0


def _billed(usage):
    if not usage:
        return None
    return {
        "input": usage.get("input_tokens", 0),
        "cache_write": usage.get("cache_creation_input_tokens", 0),
        "cache_read": usage.get("cache_read_input_tokens", 0),
        "output": usage.get("output_tokens", 0),
    }


def models(rows):
    """Model calls per model that answered, main thread and subagents, each streamed call counted once.

    A gateway with failover can answer with another model than the one asked for, so this is what ran.
    """
    calls = defaultdict(set)
    for row in rows:
        message = row.get("message") or {}
        if row.get("type") == "assistant" and message.get("model"):
            calls[message["model"]].add(message.get("id"))
    return {model: len(ids) for model, ids in sorted(calls.items())}


def summarize(rows):
    """All figures for one run, as a plain dict."""
    result = _final_result(rows)
    return {
        "peak_context": peak_context(rows),
        "final_context": final_context(rows),
        "main_thread_calls": main_thread_calls(rows),
        "compactions": compactions(rows),
        "compaction_pre_tokens": compaction_pre_tokens(rows),
        "context_before_first_edit": context_before_first_edit(rows),
        "abandoned_subagents": abandoned_subagents(rows),
        "tool_output_chars": tool_output_chars(rows),
        "num_turns": result.get("num_turns"),
        "total_cost_usd": result.get("total_cost_usd"),
        "billed_tokens": _billed(result.get("usage")),
        "models": models(rows),
    }
