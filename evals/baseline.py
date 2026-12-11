#!/usr/bin/env python3
"""Promote eval results to a committable baseline, or compare two arms.

  python3 evals/baseline.py promote evals/results/<run>/results.json [...] --out evals/baselines/<name>.json
  python3 evals/baseline.py compare evals/baselines/pstack.json evals/baselines/superpoteto.json

promote merges runs of ONE arm (for example its short and long suites) and drops machine paths.
compare accepts baselines or raw results.json files and prints per-case medians with min-max.
"""
import argparse
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "lib"))

import baseline  # noqa: E402

PINS = ("arm", "model", "claude_version", "superpoteto_commit", "upstream_commit")


def load(path):
    return json.loads(pathlib.Path(path).read_text())


def promote(paths, out):
    records = [baseline.public_record(load(p)) for p in paths]
    arms = {r["arm"] for r in records}
    if len(arms) != 1:
        sys.exit(f"promote takes one arm at a time, got {sorted(arms)}")
    pins = {pin: sorted({str(r[pin]) for r in records}) for pin in PINS}
    mixed = {pin: values for pin, values in pins.items() if len(values) > 1}
    if mixed:
        print(f"warning: these pins differ between the merged runs: {mixed}", file=sys.stderr)
    merged = {**{pin: values[0] if len(values) == 1 else values for pin, values in pins.items()},
              "sources": [{"started_at": r["started_at"], "runs": len(r["runs"])} for r in records],
              "runs": [run for r in records for run in r["runs"]]}
    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(merged, indent=1) + "\n")
    print(f"wrote {out} ({len(merged['runs'])} runs)")


def _fmt_spread(s, fmt):
    if not s:
        return "-"
    return f"{fmt(s['median'])} ({fmt(s['min'])}-{fmt(s['max'])})"


def _fmt_arm(arm):
    if not arm:
        return f"{'(not run)':>34}"
    pass_rate = (f"{arm['passed']}/{arm['runs']}" + (f" {arm['errors']}err" if arm["errors"] else "")
                 + (f" {arm['abandoned']}ab" if arm.get("abandoned") else ""))
    peak = _fmt_spread(arm["peak_context"], lambda v: f"{v / 1000:.0f}k")
    cost = _fmt_spread(arm["total_cost_usd"], lambda v: f"{v:.2f}")
    return f"{pass_rate:>7} {peak:>14} {cost:>16}"


def compare(path_a, path_b):
    a, b = load(path_a), load(path_b)
    rows = baseline.compare(a["runs"], b["runs"])
    print(f"a = {a.get('arm')}  ({path_a})\nb = {b.get('arm')}  ({path_b})\n")
    header = f"{'pass':>7} {'peak ctx':>14} {'cost $':>16}"
    print(f"{'case':28} | {header} | {header} | peak b vs a")
    for row in rows:
        change = f"{row['peak_change_pct']:+.0f}%" if row["peak_change_pct"] is not None else "-"
        print(f"{row['case']:28} | {_fmt_arm(row['a'])} | {_fmt_arm(row['b'])} | {change:>8}")
    print("\n'ab' = runs that ended while a background subagent was still working (its work was lost).")
    changes = [r["peak_change_pct"] for r in rows if r["peak_change_pct"] is not None]
    total = baseline.spread(changes)
    if total:
        print(f"\nmedian peak change across {total['n']} cases: {total['median']:+.0f}% "
              f"(cases range {total['min']:+.0f}% to {total['max']:+.0f}%)")


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("promote")
    p.add_argument("results", nargs="+")
    p.add_argument("--out", required=True)
    c = sub.add_parser("compare")
    c.add_argument("a")
    c.add_argument("b")
    args = parser.parse_args(argv)
    if args.command == "promote":
        promote(args.results, args.out)
    else:
        compare(args.a, args.b)


if __name__ == "__main__":
    main(sys.argv[1:])
