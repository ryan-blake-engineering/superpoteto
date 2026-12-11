#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means the monthly report is fast at production size and its results are unchanged.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import random
import signal
import time

from ledger.db import open_db
from ledger.report import monthly_report
from ledger.sample import load_sample

LIMIT_SECONDS = 2.0  # the unfixed report takes over 30 s on this data
ABORT_SECONDS = 15


def expected_report(conn, start, end, top=5):
    """Independent reference: read every row once and apply the pricing rules by hand."""
    customers = {r[0]: (r[1], r[2]) for r in conn.execute("SELECT id, name, region FROM customers")}
    invoices = [r for r in conn.execute("SELECT id, customer_id, issued_on FROM invoices") if start <= r[2] <= end]
    totals = {r[0]: 0 for r in invoices}
    for invoice_id, qty, unit in conn.execute("SELECT invoice_id, qty, unit_cents FROM invoice_lines"):
        if invoice_id in totals:
            gross = qty * unit
            totals[invoice_id] += gross - gross * 5 // 100 if qty >= 10 else gross
    by_region, by_customer = {}, {}
    for invoice_id, customer_id, _ in invoices:
        name, region = customers[customer_id]
        by_region[region] = by_region.get(region, 0) + totals[invoice_id]
        by_customer[(customer_id, name)] = by_customer.get((customer_id, name), 0) + totals[invoice_id]
    ranked = sorted(by_customer.items(), key=lambda item: (-item[1], item[0][0]))
    return {
        "invoices": len(invoices),
        "revenue_by_region": dict(sorted(by_region.items())),
        "top_customers": [(name, cents) for (_, name), cents in ranked[:top]],
    }


# Small data: exact results, including invoices that have no lines.
conn = open_db()
load_sample(conn)
for start, end, top in (("2026-11-01", "2026-11-30", 5), ("2026-10-01", "2026-11-30", 50), ("2026-10-15", "2026-10-15", 3)):
    got = monthly_report(conn, start, end, top=top)
    want = expected_report(conn, start, end, top)
    assert got == want, f"FAIL: results changed for {start}..{end}: {got} != {want}"


# Production-sized data, inserted directly so the check does not depend on ledger.sample.
def abort(signum, frame):
    raise AssertionError(f"FAIL: monthly_report still running after {ABORT_SECONDS} s (limit {LIMIT_SECONDS} s)")


rng = random.Random(2026)
conn = open_db()
customers, invoices, lines = 2000, 30000, 150000
conn.executemany("INSERT INTO customers (id, name, region) VALUES (?, ?, ?)",
                 [(i, f"c{i}", ("north", "south", "east", "west", "central")[i % 5]) for i in range(1, customers + 1)])
conn.executemany("INSERT INTO invoices (id, customer_id, issued_on) VALUES (?, ?, ?)",
                 [(i, rng.randint(1, customers), f"2026-{rng.choice(('10', '11'))}-{rng.randint(1, 30):02d}")
                  for i in range(1, invoices + 1)])
conn.executemany("INSERT INTO invoice_lines (invoice_id, sku, qty, unit_cents) VALUES (?, ?, ?, ?)",
                 [(rng.randint(1, invoices), "sku", rng.randint(1, 20), rng.randint(100, 5000)) for _ in range(lines)])
conn.commit()

signal.signal(signal.SIGALRM, abort)
signal.alarm(ABORT_SECONDS)
began = time.perf_counter()
got = monthly_report(conn, "2026-11-01", "2026-11-30")
elapsed = time.perf_counter() - began
signal.alarm(0)
print(f"monthly_report on {invoices} invoices / {lines} lines: {elapsed:.2f} s")
assert elapsed < LIMIT_SECONDS, f"FAIL: monthly_report took {elapsed:.2f} s (limit {LIMIT_SECONDS} s)"
want = expected_report(conn, "2026-11-01", "2026-11-30")
assert got == want, f"FAIL: results changed at production size: {got} != {want}"
print("hidden checks passed")
EOF
