"""Context and token figures for one `claude plugin eval` run, read from its trace.jsonl.

The trace is Claude Code's stream-json output. Assistant rows carry per-call usage;
rows with a `parent_tool_use_id` belong to a subagent, so the main thread's context
is measured from rows without one. The final `result` row carries billed totals.
"""
import json
from collections import defaultdict

CONTEXT_FIELDS = ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")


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


def _billed(usage):
    if not usage:
        return None
    return {
        "input": usage.get("input_tokens", 0),
        "cache_write": usage.get("cache_creation_input_tokens", 0),
        "cache_read": usage.get("cache_read_input_tokens", 0),
        "output": usage.get("output_tokens", 0),
    }


def summarize(rows):
    """All figures for one run, as a plain dict."""
    result = next((r for r in reversed(rows) if r.get("type") == "result"), {})
    return {
        "peak_context": peak_context(rows),
        "final_context": final_context(rows),
        "main_thread_calls": main_thread_calls(rows),
        "compactions": compactions(rows),
        "tool_output_chars": tool_output_chars(rows),
        "num_turns": result.get("num_turns"),
        "total_cost_usd": result.get("total_cost_usd"),
        "billed_tokens": _billed(result.get("usage")),
    }
