#!/bin/sh
# Fixture: a sales report that buckets orders by UTC day instead of the store's day.
set -eu
mkdir -p sales tests

cat > sales/__init__.py <<'EOF'
EOF

cat > sales/config.py <<'EOF'
"""Settings for the Johannesburg store."""
from datetime import timedelta, timezone

STORE_NAME = "Johannesburg"
# South Africa has no daylight saving, so a fixed offset is exact.
STORE_TZ = timezone(timedelta(hours=2), "SAST")
CURRENCY = "ZAR"
EOF

cat > sales/orders.py <<'EOF'
"""Orders as the tills export them. Timestamps are ISO 8601 in UTC."""
from collections import namedtuple
from datetime import datetime, timezone

Order = namedtuple("Order", "order_id placed_at amount_cents")


def parse_timestamp(text):
    """Parse an ISO 8601 timestamp; naive values are taken as UTC."""
    value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value


def parse_order(row):
    amount = int(row["amount_cents"])
    if amount < 0:
        raise ValueError(f"order {row['order_id']} has a negative amount")
    return Order(row["order_id"], parse_timestamp(row["placed_at"]), amount)


def load_orders(rows):
    return [parse_order(row) for row in rows]
EOF

cat > sales/report.py <<'EOF'
"""Daily sales figures for the store."""
from collections import defaultdict


def business_day(placed_at):
    """The trading day an order belongs to."""
    return placed_at.date()


def daily_totals(orders):
    """Map each trading day to the sum of its order amounts, in cents."""
    totals = defaultdict(int)
    for order in orders:
        totals[business_day(order.placed_at)] += order.amount_cents
    return dict(sorted(totals.items()))


def day_report(orders, day):
    """Order count and takings for one trading day."""
    todays = [o for o in orders if business_day(o.placed_at) == day]
    return {
        "day": day.isoformat(),
        "orders": len(todays),
        "total_cents": sum(o.amount_cents for o in todays),
    }
EOF

cat > sales/formatting.py <<'EOF'
"""Human-readable report lines."""
from sales.config import CURRENCY, STORE_NAME


def format_cents(cents):
    return f"{CURRENCY} {cents // 100}.{cents % 100:02d}"


def format_day_report(report):
    return (
        f"{STORE_NAME} {report['day']}: {report['orders']} orders, "
        f"{format_cents(report['total_cents'])}"
    )
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_report.py <<'EOF'
import unittest
from datetime import date

from sales.formatting import format_day_report
from sales.orders import load_orders
from sales.report import daily_totals, day_report

ROWS = [
    {"order_id": "A1", "placed_at": "2026-03-02T08:15:00Z", "amount_cents": "4500"},
    {"order_id": "A2", "placed_at": "2026-03-02T12:40:00Z", "amount_cents": "1250"},
    {"order_id": "A3", "placed_at": "2026-03-03T09:05:00Z", "amount_cents": "999"},
]


class ReportTest(unittest.TestCase):
    def setUp(self):
        self.orders = load_orders(ROWS)

    def test_daily_totals(self):
        self.assertEqual(
            daily_totals(self.orders),
            {date(2026, 3, 2): 5750, date(2026, 3, 3): 999},
        )

    def test_day_report(self):
        report = day_report(self.orders, date(2026, 3, 2))
        self.assertEqual(report["orders"], 2)
        self.assertEqual(
            format_day_report(report),
            "Johannesburg 2026-03-02: 2 orders, ZAR 57.50",
        )

    def test_rejects_negative_amount(self):
        with self.assertRaises(ValueError):
            load_orders([{"order_id": "X", "placed_at": "2026-03-02T08:00:00Z", "amount_cents": "-1"}])


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# sales

Daily sales reports for the Johannesburg store. Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "sales reports"
