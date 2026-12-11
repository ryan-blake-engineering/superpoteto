#!/bin/sh
# Fixture: a small shop service whose new carts share one list of lines.
set -eu
mkdir -p shop tests

cat > shop/__init__.py <<'EOF'
EOF

cat > shop/catalog.py <<'EOF'
"""Prices for everything the shop sells, in cents."""

PRICES = {
    "apple": 120,
    "pear": 150,
    "bread": 1899,
    "milk": 2450,
    "coffee": 8999,
}


def price_of(sku):
    """Unit price of `sku` in cents."""
    try:
        return PRICES[sku]
    except KeyError:
        raise ValueError(f"unknown sku: {sku}") from None
EOF

cat > shop/cart.py <<'EOF'
"""A customer's shopping cart."""
from shop.catalog import price_of


class Cart:
    def __init__(self, customer, lines=[]):
        self.customer = customer
        self.lines = lines

    def add(self, sku, qty=1):
        if qty < 1:
            raise ValueError("qty must be positive")
        price_of(sku)
        for line in self.lines:
            if line["sku"] == sku:
                line["qty"] += qty
                return
        self.lines.append({"sku": sku, "qty": qty})

    def remove(self, sku):
        self.lines[:] = [line for line in self.lines if line["sku"] != sku]

    def is_empty(self):
        return not self.lines

    def item_count(self):
        return sum(line["qty"] for line in self.lines)

    def total_cents(self):
        return sum(price_of(line["sku"]) * line["qty"] for line in self.lines)
EOF

cat > shop/store.py <<'EOF'
"""Keeps one open cart per customer until checkout."""
from shop.cart import Cart
from shop.receipts import format_receipt


class CartStore:
    def __init__(self):
        self._carts = {}

    def cart_for(self, customer):
        if customer not in self._carts:
            self._carts[customer] = Cart(customer)
        return self._carts[customer]

    def add(self, customer, sku, qty=1):
        self.cart_for(customer).add(sku, qty)

    def checkout(self, customer):
        cart = self._carts.pop(customer, None)
        if cart is None or cart.is_empty():
            raise ValueError(f"{customer} has nothing to check out")
        return format_receipt(cart)
EOF

cat > shop/receipts.py <<'EOF'
"""Plain-text receipts."""
from shop.catalog import price_of


def format_cents(cents):
    return f"R{cents // 100}.{cents % 100:02d}"


def format_receipt(cart):
    rows = [f"Receipt for {cart.customer}"]
    for line in cart.lines:
        cost = price_of(line["sku"]) * line["qty"]
        rows.append(f"{line['qty']} x {line['sku']}: {format_cents(cost)}")
    rows.append(f"Total: {format_cents(cart.total_cents())}")
    return "\n".join(rows)
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_cart.py <<'EOF'
import unittest

from shop.cart import Cart
from shop.catalog import price_of


class CartTest(unittest.TestCase):
    def test_merges_repeated_sku(self):
        cart = Cart("alice", lines=[])
        cart.add("apple", 2)
        cart.add("apple")
        self.assertEqual(cart.item_count(), 3)
        self.assertEqual(cart.total_cents(), 360)

    def test_remove(self):
        cart = Cart("alice", lines=[{"sku": "milk", "qty": 1}])
        cart.remove("milk")
        self.assertTrue(cart.is_empty())

    def test_unknown_sku(self):
        with self.assertRaises(ValueError):
            price_of("caviar")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_store.py <<'EOF'
import unittest

from shop.store import CartStore


class CartStoreTest(unittest.TestCase):
    def test_checkout_prints_receipt(self):
        store = CartStore()
        store.add("bob", "bread")
        store.add("bob", "pear", 2)
        receipt = store.checkout("bob")
        self.assertIn("2 x pear: R3.00", receipt)
        self.assertTrue(receipt.endswith("Total: R21.99"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# shop

Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "shop service"
