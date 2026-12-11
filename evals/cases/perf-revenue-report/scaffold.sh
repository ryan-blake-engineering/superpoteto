#!/bin/sh
# Fixture: a sqlite3 ledger whose monthly report runs one unindexed query per invoice.
set -eu
mkdir -p ledger tests

cat > ledger/__init__.py <<'EOF'
EOF

cat > ledger/db.py <<'EOF'
"""SQLite storage for the ledger."""
import sqlite3

SCHEMA = """
CREATE TABLE IF NOT EXISTS customers (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    region TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS invoices (
    id INTEGER PRIMARY KEY,
    customer_id INTEGER NOT NULL REFERENCES customers(id),
    issued_on TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS invoice_lines (
    id INTEGER PRIMARY KEY,
    invoice_id INTEGER NOT NULL REFERENCES invoices(id),
    sku TEXT NOT NULL,
    qty INTEGER NOT NULL,
    unit_cents INTEGER NOT NULL
);
"""


def open_db(path=":memory:"):
    """Open the ledger at `path`, creating the tables if they are missing."""
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA)
    return conn
EOF

cat > ledger/repository.py <<'EOF'
"""Queries over the ledger tables."""


def get_customer(conn, customer_id):
    return conn.execute("SELECT id, name, region FROM customers WHERE id = ?", (customer_id,)).fetchone()


def invoices_between(conn, start, end):
    """Invoices issued from `start` to `end` inclusive (ISO dates), oldest first."""
    return conn.execute(
        "SELECT id, customer_id, issued_on FROM invoices WHERE issued_on BETWEEN ? AND ? ORDER BY id",
        (start, end),
    ).fetchall()


def lines_for_invoice(conn, invoice_id):
    return conn.execute(
        "SELECT sku, qty, unit_cents FROM invoice_lines WHERE invoice_id = ? ORDER BY id",
        (invoice_id,),
    ).fetchall()
EOF

cat > ledger/pricing.py <<'EOF'
"""Pricing rules."""

BULK_QTY = 10
BULK_DISCOUNT_PERCENT = 5


def line_total(qty, unit_cents):
    """Price of one invoice line in cents. Bulk lines get a discount, rounded down to whole cents."""
    gross = qty * unit_cents
    if qty >= BULK_QTY:
        return gross - gross * BULK_DISCOUNT_PERCENT // 100
    return gross
EOF

cat > ledger/report.py <<'EOF'
"""Monthly revenue report."""
from ledger.pricing import line_total
from ledger.repository import get_customer, invoices_between, lines_for_invoice


def invoice_totals(conn, start, end):
    """(customer id, customer name, region, total cents) for each invoice in the period."""
    rows = []
    for invoice in invoices_between(conn, start, end):
        customer = get_customer(conn, invoice["customer_id"])
        total = sum(line_total(line["qty"], line["unit_cents"]) for line in lines_for_invoice(conn, invoice["id"]))
        rows.append((customer["id"], customer["name"], customer["region"], total))
    return rows


def monthly_report(conn, start, end, top=5):
    """Revenue per region, and the `top` customers by revenue (ties broken by customer id)."""
    by_region = {}
    by_customer = {}
    invoice_count = 0
    for customer_id, name, region, total in invoice_totals(conn, start, end):
        invoice_count += 1
        by_region[region] = by_region.get(region, 0) + total
        key = (customer_id, name)
        by_customer[key] = by_customer.get(key, 0) + total
    ranked = sorted(by_customer.items(), key=lambda item: (-item[1], item[0][0]))
    return {
        "invoices": invoice_count,
        "revenue_by_region": dict(sorted(by_region.items())),
        "top_customers": [(name, cents) for (_, name), cents in ranked[:top]],
    }
EOF

cat > ledger/sample.py <<'EOF'
"""Deterministic sample data for local runs and tests."""
import datetime
import random

REGIONS = ("north", "south", "east", "west")


def load_sample(conn, customers=50, invoices=200, lines_per_invoice=4, seed=7):
    rng = random.Random(seed)
    conn.executemany(
        "INSERT INTO customers (id, name, region) VALUES (?, ?, ?)",
        [(i, f"customer-{i}", REGIONS[i % len(REGIONS)]) for i in range(1, customers + 1)],
    )
    first = datetime.date(2026, 10, 1)
    conn.executemany(
        "INSERT INTO invoices (id, customer_id, issued_on) VALUES (?, ?, ?)",
        [
            (i, rng.randint(1, customers), (first + datetime.timedelta(days=rng.randrange(61))).isoformat())
            for i in range(1, invoices + 1)
        ],
    )
    conn.executemany(
        "INSERT INTO invoice_lines (invoice_id, sku, qty, unit_cents) VALUES (?, ?, ?, ?)",
        [
            (rng.randint(1, invoices), f"sku-{rng.randrange(100)}", rng.randint(1, 20), rng.randint(100, 5000))
            for _ in range(invoices * lines_per_invoice)
        ],
    )
    conn.commit()
EOF

cat > ledger/cli.py <<'EOF'
"""python3 -m ledger.cli <db path> <start> <end>: print the monthly report as JSON."""
import json
import sys

from ledger.db import open_db
from ledger.report import monthly_report


def main(argv):
    conn = open_db(argv[1])
    print(json.dumps(monthly_report(conn, argv[2], argv[3]), indent=2))


if __name__ == "__main__":
    main(sys.argv)
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_report.py <<'EOF'
import unittest

from ledger.db import open_db
from ledger.pricing import line_total
from ledger.report import monthly_report
from ledger.sample import load_sample


class PricingTest(unittest.TestCase):
    def test_bulk_discount(self):
        self.assertEqual(line_total(9, 100), 900)
        self.assertEqual(line_total(10, 99), 941)


class ReportTest(unittest.TestCase):
    def setUp(self):
        self.conn = open_db()
        load_sample(self.conn)

    def test_november(self):
        report = monthly_report(self.conn, "2026-11-01", "2026-11-30", top=2)
        self.assertEqual(report["invoices"], 94)
        self.assertEqual(sum(report["revenue_by_region"].values()), 9601244)
        self.assertEqual(len(report["top_customers"]), 2)

    def test_empty_period(self):
        report = monthly_report(self.conn, "2025-01-01", "2025-01-31")
        self.assertEqual(report, {"invoices": 0, "revenue_by_region": {}, "top_customers": []})


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# ledger

Invoices in SQLite and the monthly revenue report run by finance.
Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "ledger service"
