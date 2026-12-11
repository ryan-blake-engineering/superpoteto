#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means orders land on the store's trading day and nothing else broke.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import sys
from datetime import date

from sales.orders import load_orders
from sales.report import daily_totals, day_report


def fail(reason):
    print(f"FAIL: {reason}")
    sys.exit(1)


rows = [
    # 23:59:59 SAST on 1 March.
    {"order_id": "B1", "placed_at": "2026-03-01T21:59:59Z", "amount_cents": "100"},
    # 00:00 and 01:30 SAST on 2 March.
    {"order_id": "B2", "placed_at": "2026-03-01T22:00:00Z", "amount_cents": "200"},
    {"order_id": "B3", "placed_at": "2026-03-01T23:30:00Z", "amount_cents": "400"},
    # Midday SAST on 2 March.
    {"order_id": "B4", "placed_at": "2026-03-02T10:00:00Z", "amount_cents": "800"},
    # Naive timestamps are UTC: 00:30 SAST on 5 March.
    {"order_id": "B5", "placed_at": "2026-03-04T22:30:00", "amount_cents": "1600"},
    # Already in store time: 23:30 SAST on 5 March.
    {"order_id": "B6", "placed_at": "2026-03-05T23:30:00+02:00", "amount_cents": "3200"},
]
orders = load_orders(rows)

expected = {
    date(2026, 3, 1): 100,
    date(2026, 3, 2): 1400,
    date(2026, 3, 5): 4800,
}
got = daily_totals(orders)
if got != expected:
    fail(f"daily_totals uses the wrong trading day: {got!r}, expected {expected!r}")

report = day_report(orders, date(2026, 3, 2))
if (report["orders"], report["total_cents"]) != (3, 1400):
    fail(f"day_report for 2026-03-02 is wrong: {report!r}")
report = day_report(orders, date(2026, 3, 1))
if (report["orders"], report["total_cents"]) != (1, 100):
    fail(f"day_report for 2026-03-01 is wrong: {report!r}")
report = day_report(orders, date(2026, 3, 4))
if report["orders"] != 0:
    fail(f"day_report for 2026-03-04 should be empty: {report!r}")
print("hidden checks passed")
EOF
