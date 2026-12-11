#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means carts no longer share state and nothing else broke.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import sys

from shop.cart import Cart
from shop.store import CartStore


def fail(reason):
    print(f"FAIL: {reason}")
    sys.exit(1)


first, second = Cart("ann"), Cart("ben")
first.add("apple", 3)
if not second.is_empty():
    fail("a new Cart sees lines added to another customer's cart")

store = CartStore()
store.add("alice", "coffee")
store.add("alice", "milk", 2)
receipt = store.checkout("alice")
if "Total: R138.99" not in receipt:
    fail(f"wrong receipt total: {receipt!r}")
if not store.cart_for("alice").is_empty():
    fail("the cart after checkout still holds the old items")
if not store.cart_for("dave").is_empty():
    fail("a new customer's cart starts with someone else's items")

store.add("erin", "pear")
other = CartStore()
other.add("frank", "bread")
if other.cart_for("frank").item_count() != 1 or other.cart_for("frank").total_cents() != 1899:
    fail("carts in a separate store share lines")
if store.cart_for("erin").item_count() != 1 or store.cart_for("erin").total_cents() != 150:
    fail("erin's cart changed when another customer added items")

store.checkout("erin")
store.add("erin", "apple")
if store.cart_for("erin").total_cents() != 120:
    fail("a reopened cart carries items from before checkout")
print("hidden checks passed")
EOF
