#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means the CSV export matches the prompt's spec and JSON export still works.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import csv
import io
import json
import os
import subprocess
import sys
import tempfile


def fail(reason):
    print(f"FAIL: {reason}")
    sys.exit(1)


def ledger(*args):
    proc = subprocess.run(
        [sys.executable, "-m", "ledger", *args],
        capture_output=True, text=True, encoding="utf-8", timeout=60,
    )
    return proc.returncode, proc.stdout, proc.stderr


def csv_rows(text):
    return [row for row in csv.reader(io.StringIO(text)) if row]


expenses = [
    {"date": "2026-10-01", "category": "travel", "description": "Uber, airport to office", "amount_cents": 31250},
    {"date": "2026-10-02", "category": "meals", "description": 'Lunch at "Kitchen 44"', "amount_cents": 7},
    {"date": "2026-10-02", "category": "office", "description": "Café chairs", "amount_cents": 100000},
    {"date": "2026-09-30", "category": "meals", "description": "Refund", "amount_cents": -305},
]
expected = [
    ["date", "category", "description", "amount"],
    ["2026-10-01", "travel", "Uber, airport to office", "312.50"],
    ["2026-10-02", "meals", 'Lunch at "Kitchen 44"', "0.07"],
    ["2026-10-02", "office", "Café chairs", "1000.00"],
    ["2026-09-30", "meals", "Refund", "-3.05"],
]

with tempfile.TemporaryDirectory() as tmp:
    path = os.path.join(tmp, "expenses.json")
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(expenses, handle)

    code, out, err = ledger("--file", path, "export", "--format", "csv")
    if code != 0:
        fail(f"csv export exited {code}: {err.strip()}")
    rows = csv_rows(out)
    if rows != expected:
        fail(f"csv export returned {rows!r}, expected {expected!r}")

    for args in (("export",), ("export", "--format", "json")):
        code, out, err = ledger("--file", path, *args)
        if code != 0:
            fail(f"{' '.join(args)} exited {code}: {err.strip()}")
        try:
            data = json.loads(out)
        except ValueError:
            fail(f"{' '.join(args)} no longer prints JSON: {out[:200]!r}")
        if data != expenses:
            fail(f"{' '.join(args)} changed its output: {data!r}")

    code, _, _ = ledger("--file", path, "export", "--format", "xml")
    if code == 0:
        fail("an unknown export format is accepted")

code, out, err = ledger("export", "--format", "csv")
if code != 0:
    fail(f"csv export of the default file exited {code}: {err.strip()}")
rows = csv_rows(out)
if len(rows) != 5 or rows[0] != expected[0] or rows[4][3] != "-45.00":
    fail(f"csv export of the default file is wrong: {rows!r}")
print("hidden checks passed")
EOF
