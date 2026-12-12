"""Committable baselines, and per-case comparison of two arms.

A run's results.json holds machine paths (workspace copies, check output), so it stays
local. `public_record` keeps only the pins and metrics. `compare` reports, per case,
medians with their spread, because single runs vary too much to compare.
"""
import statistics

PUBLIC_RUN_FIELDS = (
    "case", "run", "check_passed", "subchecks", "grader_score", "error", "duration_seconds",
    "peak_context", "final_context", "main_thread_calls", "compactions", "context_before_first_edit", "abandoned_subagents",
    "tool_output_chars", "num_turns", "total_cost_usd", "billed_tokens",
)
PUBLIC_RECORD_FIELDS = (
    "arm", "model", "claude_version", "superpoteto_commit", "upstream_commit", "started_at", "partial",
)
COMPARED_METRICS = ("peak_context", "total_cost_usd", "main_thread_calls", "compactions")


def public_run(row):
    """One run's metrics, without anything that names a path on this machine."""
    return {field: row.get(field) for field in PUBLIC_RUN_FIELDS}


def public_record(record):
    """A results.json record fit to commit: pins plus public runs."""
    return {**{f: record.get(f) for f in PUBLIC_RECORD_FIELDS}, "runs": [public_run(r) for r in record["runs"]]}


def spread(values):
    """Median, min, max and count of the values that are not None, or None if there are none."""
    present = [v for v in values if v is not None]
    if not present:
        return None
    return {"median": statistics.median(present), "min": min(present), "max": max(present), "n": len(present)}


def _arm_summary(runs):
    if not runs:
        return None
    ok = [r for r in runs if not r.get("error")]
    summary = {
        "runs": len(runs),
        "passed": sum(1 for r in runs if r.get("check_passed")),
        "errors": len(runs) - len(ok),
        "abandoned": sum(1 for r in runs if r.get("abandoned_subagents")),
    }
    summary.update({metric: spread(r.get(metric) for r in ok) for metric in COMPARED_METRICS})
    return summary


def _change_pct(a, b):
    if not a or not b or not a["peak_context"] or not b["peak_context"] or not a["peak_context"]["median"]:
        return None
    return (b["peak_context"]["median"] - a["peak_context"]["median"]) / a["peak_context"]["median"] * 100


# Below this share of the floor, a's overhead is within run-to-run noise, so a percentage change of it means nothing.
MIN_OVERHEAD_SHARE = 0.10


def _overhead_change_pct(a, b, floor_peak):
    """Change in peak context above the floor (b's overhead versus a's), or None when a's overhead is unmeasurable."""
    if floor_peak is None or not a or not b or not a["peak_context"] or not b["peak_context"]:
        return None
    overhead_a = a["peak_context"]["median"] - floor_peak
    if overhead_a < floor_peak * MIN_OVERHEAD_SHARE:
        return None
    return (b["peak_context"]["median"] - floor_peak - overhead_a) / overhead_a * 100


def compare(runs_a, runs_b, runs_floor=()):
    """Per case: each arm's run counts and metric spreads, and arm b's peak-context change versus a.

    With `runs_floor` (the no-plugin arm), also the change in each arm's overhead above the floor's median peak.
    """
    cases = sorted({r["case"] for r in runs_a} | {r["case"] for r in runs_b})
    rows = []
    for case in cases:
        a = _arm_summary([r for r in runs_a if r["case"] == case])
        b = _arm_summary([r for r in runs_b if r["case"] == case])
        floor = spread(r.get("peak_context") for r in runs_floor if r["case"] == case and not r.get("error"))
        floor_peak = floor["median"] if floor else None
        rows.append({"case": case, "a": a, "b": b, "peak_change_pct": _change_pct(a, b),
                     "floor_peak": floor_peak, "overhead_change_pct": _overhead_change_pct(a, b, floor_peak)})
    return rows
