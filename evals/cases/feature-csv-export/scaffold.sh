#!/bin/sh
# Fixture: a small expense ledger CLI that can export only JSON.
set -eu
mkdir -p ledger tests data

cat > ledger/__init__.py <<'EOF'
EOF

cat > ledger/__main__.py <<'EOF'
from ledger.cli import main

raise SystemExit(main())
EOF

cat > ledger/money.py <<'EOF'
"""Amounts are stored as integer cents."""


def format_cents(cents):
    """Format cents as currency units with two decimals, e.g. 1250 -> 12.50."""
    sign = "-" if cents < 0 else ""
    cents = abs(cents)
    return f"{sign}{cents // 100}.{cents % 100:02d}"
EOF

cat > ledger/store.py <<'EOF'
"""Load expenses from a JSON file."""
import json
from datetime import date

FIELDS = ("date", "category", "description", "amount_cents")


def parse_expense(raw):
    missing = [f for f in FIELDS if f not in raw]
    if missing:
        raise ValueError(f"expense is missing {', '.join(missing)}")
    if not isinstance(raw["amount_cents"], int):
        raise ValueError("amount_cents must be an integer")
    date.fromisoformat(raw["date"])
    return {field: raw[field] for field in FIELDS}


def load_expenses(path):
    with open(path, encoding="utf-8") as handle:
        return [parse_expense(raw) for raw in json.load(handle)]
EOF

cat > ledger/exporters.py <<'EOF'
"""Serialise expenses for other tools."""
import json


def export_json(expenses):
    return json.dumps(expenses, indent=2)
EOF

cat > ledger/cli.py <<'EOF'
"""Command line: `python3 -m ledger <command>`."""
import argparse
import sys
from collections import defaultdict

from ledger.exporters import export_json
from ledger.money import format_cents
from ledger.store import load_expenses

DEFAULT_FILE = "data/expenses.json"


def summarise(expenses):
    totals = defaultdict(int)
    for expense in expenses:
        totals[expense["category"]] += expense["amount_cents"]
    return "\n".join(f"{cat}: {format_cents(total)}" for cat, total in sorted(totals.items()))


def build_parser():
    parser = argparse.ArgumentParser(prog="ledger")
    parser.add_argument("--file", default=DEFAULT_FILE, help="expenses JSON file")
    commands = parser.add_subparsers(dest="command", required=True)
    export = commands.add_parser("export", help="print every expense")
    export.add_argument("--format", choices=["json"], default="json")
    commands.add_parser("summary", help="print totals per category")
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        expenses = load_expenses(args.file)
    except (OSError, ValueError) as exc:
        print(f"ledger: {exc}", file=sys.stderr)
        return 1
    if args.command == "summary":
        print(summarise(expenses))
    else:
        print(export_json(expenses))
    return 0
EOF

cat > data/expenses.json <<'EOF'
[
  {"date": "2026-11-02", "category": "travel", "description": "Gautrain to Sandton", "amount_cents": 8650},
  {"date": "2026-11-03", "category": "meals", "description": "Team lunch", "amount_cents": 72400},
  {"date": "2026-11-07", "category": "office", "description": "Printer paper", "amount_cents": 12999},
  {"date": "2026-11-09", "category": "meals", "description": "Refund: duplicate charge", "amount_cents": -4500}
]
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_cli.py <<'EOF'
import contextlib
import io
import json
import unittest

from ledger.cli import main
from ledger.money import format_cents


def run(*argv):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = main(list(argv))
    return code, out.getvalue()


class CliTest(unittest.TestCase):
    def test_export_json(self):
        code, out = run("export")
        self.assertEqual(code, 0)
        self.assertEqual(len(json.loads(out)), 4)

    def test_summary(self):
        code, out = run("summary")
        self.assertEqual(code, 0)
        self.assertIn("meals: 679.00", out)

    def test_missing_file(self):
        code, _ = run("--file", "nope.json", "export")
        self.assertEqual(code, 1)


class MoneyTest(unittest.TestCase):
    def test_format_cents(self):
        self.assertEqual(format_cents(1250), "12.50")
        self.assertEqual(format_cents(-305), "-3.05")
        self.assertEqual(format_cents(7), "0.07")


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# ledger

Track team expenses. `python3 -m ledger export` prints them as JSON and `python3 -m ledger summary` prints totals
per category. Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "expense ledger"
