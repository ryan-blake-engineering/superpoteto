#!/bin/sh
# Fixture: a shop whose callers still use a deprecated money formatter that wraps the new one.
set -eu
mkdir -p shop tests

cat > shop/__init__.py <<'EOF'
EOF

cat > shop/money.py <<'EOF'
"""Money formatting. Amounts are integer cents."""

SYMBOLS = {"USD": "$", "EUR": "€", "GBP": "£"}


def format_money(cents, *, currency="USD", symbol=True):
    """Format `cents` in `currency` (an upper-case ISO code), e.g. "$1,234.50" or "1,234.50 USD"."""
    if currency not in SYMBOLS:
        raise ValueError(f"unknown currency {currency!r}")
    sign = "-" if cents < 0 else ""
    units, rest = divmod(abs(cents), 100)
    amount = f"{units:,}.{rest:02d}"
    if symbol:
        return f"{sign}{SYMBOLS[currency]}{amount}"
    return f"{sign}{amount} {currency}"
EOF

cat > shop/legacy_format.py <<'EOF'
"""Deprecated money formatting, kept for old callers. Use shop.money.format_money instead."""
import warnings

from shop.money import format_money


def fmt_money(cents, code="USD", with_symbol=True):
    """Deprecated: call format_money(cents, currency=..., symbol=...) instead."""
    warnings.warn(
        "fmt_money is deprecated; use shop.money.format_money",
        DeprecationWarning,
        stacklevel=2,
    )
    return format_money(cents, currency=code.upper(), symbol=with_symbol)
EOF

cat > shop/orders.py <<'EOF'
"""Sample orders. Currency codes are stored as the payment provider sends them."""

ORDERS = {
    7: {
        "id": 7,
        "customer": "ada lovelace",
        "currency": "eur",
        "lines": [{"sku": "kettle", "cents": 4599}, {"sku": "mug", "cents": 1250}],
    },
    8: {
        "id": 8,
        "customer": "grace hopper",
        "currency": "usd",
        "lines": [{"sku": "desk", "cents": 129900}, {"sku": "refund", "cents": -2500}],
    },
    9: {
        "id": 9,
        "customer": "linus torvalds",
        "currency": "gbp",
        "lines": [{"sku": "lamp", "cents": 3000}],
    },
}


def get_order(order_id):
    return ORDERS[order_id]


def order_total(order):
    return sum(line["cents"] for line in order["lines"])
EOF

cat > shop/cart.py <<'EOF'
"""Shopping cart shown on the storefront. Prices are always in US dollars."""
from shop.legacy_format import fmt_money


class Cart:
    def __init__(self, items=()):
        self.items = tuple(items)

    def add(self, sku, cents):
        return Cart(self.items + ((sku, cents),))

    def total(self):
        return sum(cents for _, cents in self.items)

    def summary(self):
        lines = [f"{sku}: {fmt_money(cents, 'USD', True)}" for sku, cents in self.items]
        lines.append(f"Total: {fmt_money(self.total())}")
        return "\n".join(lines)
EOF

cat > shop/invoice.py <<'EOF'
"""Plain-text invoices."""
from shop import legacy_format
from shop.orders import order_total


def render_invoice(order):
    currency = order["currency"]
    rows = [f"Invoice #{order['id']}"]
    for line in order["lines"]:
        rows.append(f"  {line['sku']:<10}{legacy_format.fmt_money(line['cents'], currency, False):>16}")
    rows.append(f"  {'total':<10}{legacy_format.fmt_money(order_total(order), currency, False):>16}")
    return "\n".join(rows)
EOF

cat > shop/text.py <<'EOF'
"""Text helpers used as template filters."""


def title_case(value):
    return " ".join(word.capitalize() for word in str(value).split())
EOF

cat > shop/templates.py <<'EOF'
"""Tiny template engine: "{name|filter}" placeholders, with filters looked up by dotted path."""
import importlib
import re

FILTER_PATHS = {
    "money": "shop.legacy_format.fmt_money",
    "title": "shop.text.title_case",
}

_PLACEHOLDER = re.compile(r"\{(\w+)(?:\|(\w+))?\}")


def _load_filter(name):
    module_name, _, attr = FILTER_PATHS[name].rpartition(".")
    return getattr(importlib.import_module(module_name), attr)


def render(template, context):
    def replace(match):
        value = context[match.group(1)]
        if match.group(2):
            value = _load_filter(match.group(2))(value)
        return str(value)

    return _PLACEHOLDER.sub(replace, template)
EOF

cat > shop/emails.py <<'EOF'
"""Customer e-mails."""
from shop.legacy_format import fmt_money as money
from shop.orders import order_total
from shop.templates import render

BANNER = "Free shipping on orders over {threshold|money}!"


def receipt_email(order):
    body = f"Hi {order['customer'].title()}, you paid {money(order_total(order), order['currency'])}."
    return body + "\n" + render(BANNER, {"threshold": 5000})
EOF

cat > shop/reports.py <<'EOF'
"""Finance reports."""
from shop.legacy_format import fmt_money
from shop.orders import ORDERS, order_total


def totals_by_currency():
    totals = {}
    for order in ORDERS.values():
        totals[order["currency"]] = totals.get(order["currency"], 0) + order_total(order)
    return {
        currency: fmt_money(cents, code=currency, with_symbol=False)
        for currency, cents in sorted(totals.items())
    }
EOF

cat > shop/cli.py <<'EOF'
"""Command-line entry point: python3 -m shop.cli <order id>."""
import sys

from shop.emails import receipt_email
from shop.invoice import render_invoice
from shop.orders import get_order


def main(argv):
    order = get_order(int(argv[1]))
    print(render_invoice(order))
    print()
    print(receipt_email(order))


if __name__ == "__main__":
    main(sys.argv)
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_legacy_format.py <<'EOF'
import unittest

from shop.legacy_format import fmt_money


class FmtMoneyTest(unittest.TestCase):
    def test_symbol(self):
        with self.assertWarns(DeprecationWarning):
            self.assertEqual(fmt_money(123450, "USD", True), "$1,234.50")

    def test_code_suffix(self):
        with self.assertWarns(DeprecationWarning):
            self.assertEqual(fmt_money(-5, "eur", False), "-0.05 EUR")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_shop.py <<'EOF'
import unittest

from shop.cart import Cart
from shop.emails import receipt_email
from shop.invoice import render_invoice
from shop.money import format_money
from shop.orders import get_order
from shop.reports import totals_by_currency
from shop.templates import render


class ShopTest(unittest.TestCase):
    def test_format_money(self):
        self.assertEqual(format_money(123450), "$1,234.50")
        self.assertEqual(format_money(99, currency="GBP", symbol=False), "0.99 GBP")

    def test_cart(self):
        cart = Cart().add("tea", 450).add("pot", 2000)
        self.assertEqual(cart.summary(), "tea: $4.50\npot: $20.00\nTotal: $24.50")

    def test_invoice(self):
        self.assertIn("58.49 EUR", render_invoice(get_order(7)))

    def test_receipt(self):
        self.assertTrue(receipt_email(get_order(9)).startswith("Hi Linus Torvalds, you paid £30.00."))

    def test_reports(self):
        self.assertEqual(totals_by_currency()["usd"], "1,274.00 USD")

    def test_template(self):
        self.assertEqual(render("{name|title} owes {due|money}", {"name": "ada", "due": 700}), "Ada owes $7.00")


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# shop

Amounts are integer cents. Format them with `shop.money.format_money`; `shop.legacy_format.fmt_money` is
deprecated. Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "shop service"
