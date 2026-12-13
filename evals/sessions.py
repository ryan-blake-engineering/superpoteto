#!/usr/bin/env python3
"""Measure real Claude Code sessions from their transcripts: context, compactions, gateway swaps and cost.

Usage:
  python3 evals/sessions.py --since 2026-12-01
  python3 evals/sessions.py --since 2026-12-14 --plugin superpoteto --json /tmp/sessions.json

Each session is labelled by the poteto-mode it ran (`superpoteto`, `pstack`, or `none`). `drops` counts large
falls in context with no compaction boundary: a gateway such as Claude Burst shortening what is sent. `mismatch`
counts calls answered by another model than Claude Code requested, which a gateway's failover causes.
The output names your projects, so keep it local. See evals/README.md, "Real sessions".
"""
import argparse
import datetime
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "lib"))

import sessions  # noqa: E402

DEFAULT_ROOT = pathlib.Path.home() / ".claude" / "projects"


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=pathlib.Path, default=DEFAULT_ROOT, help="Claude Code projects folder")
    parser.add_argument("--since", type=datetime.date.fromisoformat, help="only sessions started on or after this date")
    parser.add_argument("--until", type=datetime.date.fromisoformat, help="only sessions started before this date")
    parser.add_argument("--plugin", help="only sessions labelled superpoteto, pstack or none")
    parser.add_argument("--min-calls", type=int, default=20, help="skip sessions with fewer main-thread calls (default 20)")
    parser.add_argument("--json", type=pathlib.Path, help="also write every session's figures to this file")
    return parser.parse_args(argv)


def wanted(row, args):
    if row["calls"] < args.min_calls or (args.plugin and row["plugin"] != args.plugin):
        return False
    day = datetime.date.fromisoformat(row["started"][:10]) if row["started"] else None
    if args.since and (day is None or day < args.since):
        return False
    return not (args.until and (day is None or day >= args.until))


def fmt(value, spec=",.0f"):
    return "-" if value is None else format(value, spec)


def print_sessions(rows):
    print(f"{'started':16} {'plugin':11} {'project':22} {'calls':>5} {'peak':>9} {'compact':>7} {'drops':>5} {'mismatch':>8} {'cost $':>7}")
    for r in rows:
        print(f"{r['started'][:16]:16} {r['plugin']:11} {(r['project'] or '-')[:22]:22} {r['calls']:>5} "
              f"{r['peak_context']:>9,} {r['compactions']:>7} {r['unexplained_drops']:>5} {r['model_mismatches']:>8} "
              f"{fmt(r['cost_usd'], '.2f'):>7}")


def print_rollup(summary):
    print(f"\n{'plugin':11} {'sessions':>8} {'calls':>6} {'peak ctx':>9} {'compact':>7} {'$/call':>7}")
    for name, s in summary.items():
        print(f"{name:11} {s['sessions']:>8} {fmt(s['median_calls']):>6} {fmt(s['median_peak_context']):>9} "
              f"{fmt(s['compactions_per_session'], '.1f'):>7} {fmt(s['median_cost_per_call'], '.3f'):>7}")


def main(argv):
    args = parse_args(argv)
    rows = []
    for path in sessions.transcripts(args.root):
        row = {"session": path.stem, **sessions.summarize(sessions.load(path))}
        if wanted(row, args):
            rows.append(row)
    rows.sort(key=lambda r: r["started"] or "")
    if not rows:
        sys.exit("no sessions matched")
    print_sessions(rows)
    print_rollup(sessions.rollup(rows))
    if args.json:
        args.json.write_text(json.dumps({"sessions": rows, "rollup": sessions.rollup(rows)}, indent=1) + "\n")
        print(f"\nwritten: {args.json}")


if __name__ == "__main__":
    main(sys.argv[1:])
