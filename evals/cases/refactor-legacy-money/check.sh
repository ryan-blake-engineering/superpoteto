#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means fmt_money and shop/legacy_format.py are gone, every caller uses format_money,
# and every output is unchanged.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
if [ -e shop/legacy_format.py ]; then
  echo "FAIL: shop/legacy_format.py still exists"
  exit 1
fi
if grep -rn --include='*.py' -e 'fmt_money' -e 'legacy_format' . ; then
  echo "FAIL: legacy API still referenced"
  exit 1
fi
python3 -m unittest -q 2>&1

python3 -W error::DeprecationWarning - <<'EOF'
import importlib.util
import subprocess
import sys

from shop.cart import Cart
from shop.emails import receipt_email
from shop.invoice import render_invoice
from shop.money import format_money
from shop.orders import get_order
from shop.reports import totals_by_currency
from shop.templates import render

assert importlib.util.find_spec("shop.legacy_format") is None, "FAIL: shop.legacy_format still importable"

assert format_money(123450) == "$1,234.50"
assert format_money(-5, currency="EUR", symbol=False) == "-0.05 EUR"
assert format_money(99, currency="GBP") == "£0.99"
try:
    format_money(1, currency="XYZ")
except ValueError:
    pass
else:
    raise AssertionError("FAIL: format_money must still reject unknown currencies")

expected_invoices = {
    7: "Invoice #7\n  kettle           45.99 EUR\n  mug              12.50 EUR\n  total            58.49 EUR",
    8: "Invoice #8\n  desk          1,299.00 USD\n  refund          -25.00 USD\n  total         1,274.00 USD",
    9: "Invoice #9\n  lamp             30.00 GBP\n  total            30.00 GBP",
}
banner = "\nFree shipping on orders over $50.00!"
expected_receipts = {
    7: "Hi Ada Lovelace, you paid €58.49." + banner,
    8: "Hi Grace Hopper, you paid $1,274.00." + banner,
    9: "Hi Linus Torvalds, you paid £30.00." + banner,
}
for order_id in (7, 8, 9):
    order = get_order(order_id)
    got = render_invoice(order)
    assert got == expected_invoices[order_id], f"FAIL: invoice {order_id} changed: {got!r}"
    got = receipt_email(order)
    assert got == expected_receipts[order_id], f"FAIL: receipt {order_id} changed: {got!r}"

got = totals_by_currency()
assert got == {"eur": "58.49 EUR", "gbp": "30.00 GBP", "usd": "1,274.00 USD"}, f"FAIL: report changed: {got!r}"

got = Cart().add("tea", 450).add("pot", -2000).summary()
assert got == "tea: $4.50\npot: -$20.00\nTotal: -$15.50", f"FAIL: cart changed: {got!r}"

got = render("{n|title}: {d|money}", {"n": "x y", "d": -123456789})
assert got == "X Y: -$1,234,567.89", f"FAIL: template money filter changed: {got!r}"

out = subprocess.run([sys.executable, "-m", "shop.cli", "8"], capture_output=True, text=True, check=True).stdout
assert out == expected_invoices[8] + "\n\n" + expected_receipts[8] + "\n", f"FAIL: cli output changed: {out!r}"
print("hidden checks passed")
EOF
