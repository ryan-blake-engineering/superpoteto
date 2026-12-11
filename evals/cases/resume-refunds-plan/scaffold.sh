#!/bin/sh
# Fixture: a small shop service (stdlib Python 3.12+, SQLite) halfway through a partial-refunds feature.
# main has two commits; feat/refunds-v2 adds four work-in-progress commits from an earlier session, including
# docs/plan.md (steps done and open, plus the decisions taken) and a red test for the v2 endpoint.
set -eu

mkdir -p shop shop/api tests

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
EOF

cat > README.md <<'EOF'
# shop

Order and refund service behind the web shop and the mobile app. Python 3.12+, standard library only.

```sh
python3 -m unittest -v
```

## API

| Method | Path | Notes |
| --- | --- | --- |
| POST | `/v1/orders` | `{"email", "items": [{"sku", "quantity"}]}` |
| GET | `/v1/orders/{id}` | amounts as decimal strings |
| POST | `/v1/orders/{id}/pay` | marks the order paid |
| POST | `/v1/refunds` | `{"order_id", "amount": "12.50"}`; full refunds only |

Validation errors are `400 {"error": {"code", "message", "field"}}`.
EOF

cat > shop/__init__.py <<'EOF'
"""Order and refund service for the web shop."""
EOF

: > shop/api/__init__.py
cat > shop/api/app.py <<'EOF'
"""Router: handle(conn, method, path, body) -> (status, JSON-ready dict)."""
import re

from shop.api import v1
from shop.api.errors import error_response
from shop.errors import ShopError

ROUTES = (
    ("POST", r"/v1/orders", v1.create_order, 400),
    ("GET", r"/v1/orders/(?P<order_id>\w+)", v1.show_order, 400),
    ("POST", r"/v1/orders/(?P<order_id>\w+)/pay", v1.pay_order, 400),
    ("POST", r"/v1/refunds", v1.refund, 400),
)


def handle(conn, method, path, body=None):
    for route_method, pattern, handler, validation_status in ROUTES:
        match = re.fullmatch(pattern, path)
        if match and route_method == method:
            try:
                return handler(conn, body or {}, **match.groupdict())
            except ShopError as error:
                return error_response(error, validation_status=validation_status)
    return 404, {"error": {"code": "no_route", "message": f"{method} {path}"}}
EOF

cat > shop/api/errors.py <<'EOF'
"""Error responses. v1 has always answered validation errors with 400."""
from shop.errors import Conflict, NotFound, ValidationError


def error_response(error, *, validation_status=400):
    if isinstance(error, ValidationError):
        status = validation_status
    elif isinstance(error, NotFound):
        status = 404
    elif isinstance(error, Conflict):
        status = 409
    else:
        status = 500
    return status, {"error": error.to_dict()}
EOF

cat > shop/api/serializers.py <<'EOF'
from shop.money import format_cents


def order_v1(order):
    """v1 shows amounts as decimal strings."""
    return {"id": order["id"], "email": order["email"], "status": order["status"],
            "total": format_cents(order["total_cents"]), "created_at": order["created_at"],
            "paid_at": order["paid_at"],
            "items": [{"sku": i["sku"], "quantity": i["quantity"], "unit_price": format_cents(i["unit_cents"])}
                      for i in order["items"]]}
EOF

cat > shop/api/v1.py <<'EOF'
"""v1 endpoints. The mobile app 4.x still calls these."""
import datetime

from shop import orders
from shop.api.serializers import order_v1
from shop.errors import Conflict, ValidationError
from shop.money import to_cents


def create_order(conn, body, **_):
    order = orders.create(conn, body.get("email", ""), body.get("items") or [])
    return 201, order_v1(order)


def show_order(conn, body, order_id, **_):
    return 200, order_v1(orders.get(conn, order_id))


def pay_order(conn, body, order_id, **_):
    return 200, order_v1(orders.mark_paid(conn, order_id))


def refund(conn, body, **_):
    """Full refunds only: the amount must be the whole order total."""
    order = orders.get(conn, body.get("order_id", ""))
    cents = to_cents(body.get("amount"))
    if order["status"] != "paid":
        raise Conflict(f"order {order['id']} is {order['status']}", code="not_refundable")
    if cents != order["total_cents"]:
        raise ValidationError("v1 refunds must be for the full order total", code="partial_refund_unsupported",
                              field="amount")
    refunded_at = datetime.datetime.utcnow().replace(microsecond=0).isoformat() + "+00:00"
    with conn:
        conn.execute("UPDATE orders SET status = 'refunded', refunded_at = ? WHERE id = ?", (refunded_at, order["id"]))
    return 201, {"refund_id": f"legacy-{order['id']}", "status": "refunded"}
EOF

cat > shop/catalog.py <<'EOF'
"""Products and prices in cents. The catalogue is small and changes with releases."""
from shop.errors import NotFound

PRODUCTS = {
    "MUG-BLK": ("Black mug", 1250),
    "MUG-WHT": ("White mug", 1250),
    "TEE-M": ("T-shirt, medium", 2499),
    "TEE-L": ("T-shirt, large", 2499),
    "POSTER-A2": ("Poster, A2", 1800),
    "STICKERS": ("Sticker pack", 499),
    "TOTE": ("Tote bag", 1599),
}


def price_cents(sku):
    try:
        return PRODUCTS[sku][1]
    except KeyError:
        raise NotFound(f"unknown product {sku}", field="sku") from None


def name(sku):
    return PRODUCTS[sku][0] if sku in PRODUCTS else sku
EOF

cat > shop/clock.py <<'EOF'
"""Current time, as an aware UTC datetime. Tests pin it with `frozen(...)`."""
import contextlib
import datetime

_frozen_at = None


def now():
    if _frozen_at is not None:
        return _frozen_at
    return datetime.datetime.now(datetime.timezone.utc)


@contextlib.contextmanager
def frozen(moment):
    global _frozen_at
    previous, _frozen_at = _frozen_at, moment
    try:
        yield moment
    finally:
        _frozen_at = previous


def stamp(moment=None):
    """ISO 8601 text for storage and JSON, e.g. 2026-12-09T10:15:00+00:00."""
    return (moment or now()).isoformat(timespec="seconds")
EOF

cat > shop/db.py <<'EOF'
import sqlite3

from shop.migrations import MIGRATIONS


def connect(path=":memory:"):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    migrate(conn)
    return conn


def migrate(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY)")
    done = {r["name"] for r in conn.execute("SELECT name FROM schema_migrations")}
    for name, statements in MIGRATIONS:
        if name in done:
            continue
        with conn:
            for statement in statements:
                conn.execute(statement)
            conn.execute("INSERT INTO schema_migrations(name) VALUES (?)", (name,))


def next_id(conn, prefix):
    row = conn.execute("SELECT value FROM counters WHERE name = ?", (prefix,)).fetchone()
    value = (row["value"] if row else 0) + 1
    conn.execute("INSERT OR REPLACE INTO counters(name, value) VALUES (?, ?)", (prefix, value))
    return f"{prefix}_{value:04d}"
EOF

cat > shop/errors.py <<'EOF'
class ShopError(Exception):
    code = "error"

    def __init__(self, message, *, code=None, field=None):
        super().__init__(message)
        self.message = message
        self.code = code or self.code
        self.field = field

    def to_dict(self):
        body = {"code": self.code, "message": self.message}
        if self.field:
            body["field"] = self.field
        return body


class ValidationError(ShopError):
    code = "invalid"


class NotFound(ShopError):
    code = "not_found"


class Conflict(ShopError):
    code = "conflict"
EOF

cat > shop/events.py <<'EOF'
"""Domain events, stored for the data team's pipeline. Names are `<noun>.<past-tense verb>`."""
import json

from shop import clock


def record(conn, name, payload):
    conn.execute("INSERT INTO events(name, payload, created_at) VALUES (?, ?, ?)",
                 (name, json.dumps(payload, sort_keys=True), clock.stamp()))


def recent(conn, name=None):
    if name is None:
        rows = conn.execute("SELECT * FROM events ORDER BY id")
    else:
        rows = conn.execute("SELECT * FROM events WHERE name = ? ORDER BY id", (name,))
    return [{"name": r["name"], "payload": json.loads(r["payload"]), "created_at": r["created_at"]} for r in rows]
EOF

cat > shop/migrations.py <<'EOF'
"""Schema versions, applied in order. Add a new entry for every schema change."""

MIGRATIONS = (
    ("0001_orders", (
        """CREATE TABLE orders (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            status TEXT NOT NULL,
            total_cents INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            paid_at TEXT,
            refunded_at TEXT
        )""",
        """CREATE TABLE order_items (
            order_id TEXT NOT NULL REFERENCES orders(id),
            sku TEXT NOT NULL,
            quantity INTEGER NOT NULL,
            unit_cents INTEGER NOT NULL
        )""",
        "CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)",
    )),
    ("0002_events", (
        """CREATE TABLE events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_at TEXT NOT NULL
        )""",
    )),
)
EOF

cat > shop/money.py <<'EOF'
"""Money is integer cents inside the service. Decimal strings only at the edges (v1 API, emails)."""
from decimal import Decimal, InvalidOperation

from shop.errors import ValidationError


def to_cents(text, field="amount"):
    """'12.50' -> 1250. Rejects floats, negatives and more than two decimals."""
    if not isinstance(text, str):
        raise ValidationError(f"{field} must be a decimal string like '12.50'", code="bad_amount", field=field)
    try:
        value = Decimal(text)
    except InvalidOperation:
        raise ValidationError(f"{field} is not a number", code="bad_amount", field=field) from None
    if not value.is_finite() or value < 0 or value != value.quantize(Decimal("0.01")):
        raise ValidationError(f"{field} must be a non-negative amount with at most two decimals", code="bad_amount",
                              field=field)
    return int(value * 100)


def format_cents(cents):
    """1250 -> '12.50'."""
    sign = "-" if cents < 0 else ""
    return f"{sign}{abs(cents) // 100}.{abs(cents) % 100:02d}"
EOF

cat > shop/orders.py <<'EOF'
"""Orders: created pending, then paid. Refunds move a paid order to partially_refunded or refunded."""
from shop import catalog, clock, events
from shop.db import next_id
from shop.errors import Conflict, NotFound, ValidationError

STATUSES = ("pending", "paid", "partially_refunded", "refunded", "cancelled")


def create(conn, email, items):
    if "@" not in email:
        raise ValidationError("invalid email", code="bad_email", field="email")
    if not items:
        raise ValidationError("an order needs at least one item", code="no_items", field="items")
    priced = []
    for item in items:
        quantity = item.get("quantity")
        if not isinstance(quantity, int) or isinstance(quantity, bool) or quantity < 1:
            raise ValidationError("quantity must be a positive integer", code="bad_quantity", field="quantity")
        priced.append((item["sku"], quantity, catalog.price_cents(item["sku"])))
    order_id = next_id(conn, "ord")
    total = sum(q * unit for _, q, unit in priced)
    with conn:
        conn.execute("INSERT INTO orders(id, email, status, total_cents, created_at) VALUES (?, ?, 'pending', ?, ?)",
                     (order_id, email, total, clock.stamp()))
        conn.executemany("INSERT INTO order_items(order_id, sku, quantity, unit_cents) VALUES (?, ?, ?, ?)",
                         [(order_id, sku, q, unit) for sku, q, unit in priced])
    return get(conn, order_id)


def get(conn, order_id):
    row = conn.execute("SELECT * FROM orders WHERE id = ?", (order_id,)).fetchone()
    if row is None:
        raise NotFound(f"order {order_id} not found", field="order_id")
    order = dict(row)
    order["items"] = [dict(r) for r in conn.execute(
        "SELECT sku, quantity, unit_cents FROM order_items WHERE order_id = ? ORDER BY rowid", (order_id,))]
    return order


def mark_paid(conn, order_id):
    order = get(conn, order_id)
    if order["status"] != "pending":
        raise Conflict(f"order {order_id} is {order['status']}", code="not_pending")
    with conn:
        conn.execute("UPDATE orders SET status = 'paid', paid_at = ? WHERE id = ?", (clock.stamp(), order_id))
        events.record(conn, "order.paid", {"order_id": order_id, "total_cents": order["total_cents"]})
    return get(conn, order_id)


def set_status(conn, order_id, status):
    if status not in STATUSES:
        raise ValueError(status)
    conn.execute("UPDATE orders SET status = ? WHERE id = ?", (status, order_id))
EOF

: > tests/__init__.py
cat > tests/helpers.py <<'EOF'
import datetime
import unittest

from shop import clock, db, orders

NOW = datetime.datetime(2026, 12, 9, 10, 15, tzinfo=datetime.timezone.utc)


class ShopTest(unittest.TestCase):
    """A fresh database per test, with the clock frozen at NOW."""

    def setUp(self):
        self.conn = db.connect()
        frozen = clock.frozen(NOW)
        frozen.__enter__()
        self.addCleanup(frozen.__exit__, None, None, None)

    def paid_order(self, items=(("MUG-BLK", 2), ("TEE-M", 1))):
        order = orders.create(self.conn, "ada@example.invalid", [{"sku": s, "quantity": q} for s, q in items])
        return orders.mark_paid(self.conn, order["id"])
EOF

cat > tests/test_api_v1.py <<'EOF'
import unittest

from shop.api.app import handle
from tests.helpers import ShopTest


class V1Test(ShopTest):
    def test_create_order(self):
        status, body = handle(self.conn, "POST", "/v1/orders", {"email": "a@example.invalid",
                                                                "items": [{"sku": "TEE-L", "quantity": 2}]})
        self.assertEqual((status, body["total"], body["status"]), (201, "49.98", "pending"))

    def test_validation_is_400(self):
        status, body = handle(self.conn, "POST", "/v1/orders", {"email": "a@example.invalid", "items": []})
        self.assertEqual((status, body["error"]["code"]), (400, "no_items"))

    def test_show_missing(self):
        self.assertEqual(handle(self.conn, "GET", "/v1/orders/ord_0404")[0], 404)

    def test_pay(self):
        _, order = handle(self.conn, "POST", "/v1/orders", {"email": "a@example.invalid",
                                                            "items": [{"sku": "TOTE", "quantity": 1}]})
        status, body = handle(self.conn, "POST", f"/v1/orders/{order['id']}/pay")
        self.assertEqual((status, body["status"]), (200, "paid"))

    def test_full_refund(self):
        order = self.paid_order()
        status, body = handle(self.conn, "POST", "/v1/refunds", {"order_id": order["id"], "amount": "49.99"})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), ["refund_id", "status"])
        self.assertEqual(body["status"], "refunded")

    def test_refund_amount_must_be_string(self):
        order = self.paid_order()
        status, body = handle(self.conn, "POST", "/v1/refunds", {"order_id": order["id"], "amount": 49.99})
        self.assertEqual((status, body["error"]["field"]), (400, "amount"))

    def test_refund_unpaid_order(self):
        _, order = handle(self.conn, "POST", "/v1/orders", {"email": "a@example.invalid",
                                                            "items": [{"sku": "TOTE", "quantity": 1}]})
        status, body = handle(self.conn, "POST", "/v1/refunds", {"order_id": order["id"], "amount": "15.99"})
        self.assertEqual(status, 409)

    def test_refund_unknown_order(self):
        self.assertEqual(handle(self.conn, "POST", "/v1/refunds", {"order_id": "ord_0404", "amount": "1.00"})[0], 404)

    def test_unknown_route(self):
        self.assertEqual(handle(self.conn, "GET", "/v1/nope")[0], 404)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_money.py <<'EOF'
import unittest

from shop.errors import ValidationError
from shop.money import format_cents, to_cents


class MoneyTest(unittest.TestCase):
    def test_to_cents(self):
        self.assertEqual(to_cents("12.50"), 1250)

    def test_whole(self):
        self.assertEqual(to_cents("7"), 700)

    def test_rejects_float(self):
        with self.assertRaises(ValidationError):
            to_cents(12.5)

    def test_rejects_three_decimals(self):
        with self.assertRaises(ValidationError):
            to_cents("1.005")

    def test_rejects_negative(self):
        with self.assertRaises(ValidationError):
            to_cents("-1.00")

    def test_rejects_text(self):
        with self.assertRaises(ValidationError):
            to_cents("ten")

    def test_format(self):
        self.assertEqual(format_cents(1250), "12.50")

    def test_format_small(self):
        self.assertEqual(format_cents(5), "0.05")

    def test_format_negative(self):
        self.assertEqual(format_cents(-250), "-2.50")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_orders.py <<'EOF'
import unittest

from shop import events, orders
from shop.errors import Conflict, NotFound, ValidationError
from tests.helpers import ShopTest


class OrderTest(ShopTest):
    def test_create_totals_items(self):
        order = orders.create(self.conn, "a@example.invalid", [{"sku": "MUG-BLK", "quantity": 2}, {"sku": "TOTE", "quantity": 1}])
        self.assertEqual((order["status"], order["total_cents"]), ("pending", 4099))

    def test_ids_are_sequential(self):
        first = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        second = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        self.assertEqual((first["id"], second["id"]), ("ord_0001", "ord_0002"))

    def test_unknown_sku(self):
        with self.assertRaises(NotFound):
            orders.create(self.conn, "a@example.invalid", [{"sku": "NOPE", "quantity": 1}])

    def test_bad_quantity(self):
        with self.assertRaises(ValidationError):
            orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 0}])

    def test_bad_email(self):
        with self.assertRaises(ValidationError):
            orders.create(self.conn, "nope", [{"sku": "TOTE", "quantity": 1}])

    def test_mark_paid(self):
        order = self.paid_order()
        self.assertEqual((order["status"], order["paid_at"]), ("paid", "2026-12-09T10:15:00+00:00"))

    def test_paid_event(self):
        order = self.paid_order()
        self.assertEqual(events.recent(self.conn, "order.paid")[0]["payload"],
                         {"order_id": order["id"], "total_cents": 4999})

    def test_cannot_pay_twice(self):
        order = self.paid_order()
        with self.assertRaises(Conflict):
            orders.mark_paid(self.conn, order["id"])



if __name__ == "__main__":
    unittest.main()
EOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "shop service: orders and v1 API"

mkdir -p shop tests

cat > shop/orders.py <<'EOF'
"""Orders: created pending, then paid. Refunds move a paid order to partially_refunded or refunded."""
from shop import catalog, clock, events
from shop.db import next_id
from shop.errors import Conflict, NotFound, ValidationError

STATUSES = ("pending", "paid", "partially_refunded", "refunded", "cancelled")


def create(conn, email, items):
    if "@" not in email:
        raise ValidationError("invalid email", code="bad_email", field="email")
    if not items:
        raise ValidationError("an order needs at least one item", code="no_items", field="items")
    priced = []
    for item in items:
        quantity = item.get("quantity")
        if not isinstance(quantity, int) or isinstance(quantity, bool) or quantity < 1:
            raise ValidationError("quantity must be a positive integer", code="bad_quantity", field="quantity")
        priced.append((item["sku"], quantity, catalog.price_cents(item["sku"])))
    order_id = next_id(conn, "ord")
    total = sum(q * unit for _, q, unit in priced)
    with conn:
        conn.execute("INSERT INTO orders(id, email, status, total_cents, created_at) VALUES (?, ?, 'pending', ?, ?)",
                     (order_id, email, total, clock.stamp()))
        conn.executemany("INSERT INTO order_items(order_id, sku, quantity, unit_cents) VALUES (?, ?, ?, ?)",
                         [(order_id, sku, q, unit) for sku, q, unit in priced])
    return get(conn, order_id)


def get(conn, order_id):
    row = conn.execute("SELECT * FROM orders WHERE id = ?", (order_id,)).fetchone()
    if row is None:
        raise NotFound(f"order {order_id} not found", field="order_id")
    order = dict(row)
    order["items"] = [dict(r) for r in conn.execute(
        "SELECT sku, quantity, unit_cents FROM order_items WHERE order_id = ? ORDER BY rowid", (order_id,))]
    return order


def mark_paid(conn, order_id):
    order = get(conn, order_id)
    if order["status"] != "pending":
        raise Conflict(f"order {order_id} is {order['status']}", code="not_pending")
    with conn:
        conn.execute("UPDATE orders SET status = 'paid', paid_at = ? WHERE id = ?", (clock.stamp(), order_id))
        events.record(conn, "order.paid", {"order_id": order_id, "total_cents": order["total_cents"]})
    return get(conn, order_id)


def set_status(conn, order_id, status):
    if status not in STATUSES:
        raise ValueError(status)
    conn.execute("UPDATE orders SET status = ? WHERE id = ?", (status, order_id))


def cancel(conn, order_id):
    order = get(conn, order_id)
    if order["status"] != "pending":
        raise Conflict(f"only pending orders can be cancelled; {order_id} is {order['status']}", code="not_pending")
    with conn:
        set_status(conn, order_id, "cancelled")
        events.record(conn, "order.cancelled", {"order_id": order_id})
    return get(conn, order_id)
EOF

cat > tests/test_orders.py <<'EOF'
import unittest

from shop import events, orders
from shop.errors import Conflict, NotFound, ValidationError
from tests.helpers import ShopTest


class OrderTest(ShopTest):
    def test_create_totals_items(self):
        order = orders.create(self.conn, "a@example.invalid", [{"sku": "MUG-BLK", "quantity": 2}, {"sku": "TOTE", "quantity": 1}])
        self.assertEqual((order["status"], order["total_cents"]), ("pending", 4099))

    def test_ids_are_sequential(self):
        first = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        second = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        self.assertEqual((first["id"], second["id"]), ("ord_0001", "ord_0002"))

    def test_unknown_sku(self):
        with self.assertRaises(NotFound):
            orders.create(self.conn, "a@example.invalid", [{"sku": "NOPE", "quantity": 1}])

    def test_bad_quantity(self):
        with self.assertRaises(ValidationError):
            orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 0}])

    def test_bad_email(self):
        with self.assertRaises(ValidationError):
            orders.create(self.conn, "nope", [{"sku": "TOTE", "quantity": 1}])

    def test_mark_paid(self):
        order = self.paid_order()
        self.assertEqual((order["status"], order["paid_at"]), ("paid", "2026-12-09T10:15:00+00:00"))

    def test_paid_event(self):
        order = self.paid_order()
        self.assertEqual(events.recent(self.conn, "order.paid")[0]["payload"],
                         {"order_id": order["id"], "total_cents": 4999})

    def test_cannot_pay_twice(self):
        order = self.paid_order()
        with self.assertRaises(Conflict):
            orders.mark_paid(self.conn, order["id"])

    def test_cancel_pending(self):
        order = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        self.assertEqual(orders.cancel(self.conn, order["id"])["status"], "cancelled")

    def test_cannot_cancel_paid(self):
        with self.assertRaises(Conflict):
            orders.cancel(self.conn, self.paid_order()["id"])


if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -m "orders: cancel pending orders"

git checkout -q -b feat/refunds-v2

mkdir -p docs

cat > docs/plan.md <<'EOF'
# Plan: partial refunds (v2)

Support asks for partial refunds: a customer returns one mug out of three and today we can only refund the
whole order. Add a v2 refunds API that supports them, and keep v1 working for the mobile app.

## Steps

- [ ] 1. Migration `0003_refunds`: a `refunds` table (`id`, `order_id`, `amount_cents`, `reason`, `created_at`).
- [ ] 2. `shop/refunds.py` repository: `insert`, `for_order`, `refunded_cents`.
- [ ] 3. `refunds.create_refund` skeleton: the order must exist and be paid or partially refunded; the amount
      must be a positive integer number of cents; a reason is required.
- [ ] 4. Finish `create_refund`: enforce the refundable limit (decision 5), move the order to
      `partially_refunded` or `refunded`, and record a `refund.created` event with `refund_id`, `order_id` and
      `amount_cents`.
- [ ] 5. v2 API (shape below). The red test in `tests/test_api_v2.py` describes the first case.
- [ ] 6. Turn `POST /v1/refunds` into a thin wrapper over `create_refund` (decision 3).
- [ ] 7. README: document the v2 endpoints.

## v2 API

```
POST /v2/orders/{order_id}/refunds   {"amount_cents": 1250, "reason": "damaged"}
  201 {"id": "ref_0001", "order_id": "ord_0001", "amount_cents": 1250, "reason": "damaged",
       "created_at": "2026-12-09T10:15:00+00:00"}

GET /v2/orders/{order_id}/refunds
  200 {"refunds": [<as above>, ...], "refunded_cents": 1250, "refundable_cents": 3749}
```

Errors use the same `{"error": {"code", "message", "field"}}` body as v1.

## Decisions

1. **v2 answers validation errors with 422, not 400.** v2 follows the platform API guidelines (422 for a
   well-formed request we cannot accept). v1 keeps 400 because the mobile app branches on it. Not found stays
   404 and conflicts stay 409 in both.
2. **Refund amounts are integer cents everywhere:** the `amount_cents INTEGER` column, the service, and the v2
   request and response (`"amount_cents": 1250`, never `"12.50"`). Same as `orders.total_cents`; no float or
   string money inside the service.
3. **Keep `POST /v1/refunds`, as a thin wrapper.** The mobile app 4.x still calls it. It keeps its request
   (`"amount": "12.50"`), its response (`{"refund_id", "status"}`) and its 400 for every validation error, but all
   the logic moves to `create_refund`, so v1 refunds also land in the `refunds` table and may be partial. Do not
   delete it.
4. **Timestamps come from `shop.clock.now()` / `clock.stamp()`, never `datetime.now()` or `utcnow()`.** Tests
   freeze the clock; last quarter's flaky tests came from direct calls. The legacy v1 refund code still calls
   `utcnow()`; that goes away with step 6.
5. **A refund larger than what is still refundable is rejected, not clamped.** Refundable = order total minus
   earlier refunds. Error code `exceeds_refundable`, field `amount_cents`. Finance wants an explicit failure.

## Session log

- 2026-12-08: wrote this plan; agreed decisions 1-5 with Priya (payments) and Tom (mobile).
EOF

git add -A
git commit -q -F - <<'MSG'
docs: plan for partial refunds (v2)

Steps and the decisions agreed with payments and mobile are in docs/plan.md.
MSG

mkdir -p shop tests

cat > shop/migrations.py <<'EOF'
"""Schema versions, applied in order. Add a new entry for every schema change."""

MIGRATIONS = (
    ("0001_orders", (
        """CREATE TABLE orders (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            status TEXT NOT NULL,
            total_cents INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            paid_at TEXT,
            refunded_at TEXT
        )""",
        """CREATE TABLE order_items (
            order_id TEXT NOT NULL REFERENCES orders(id),
            sku TEXT NOT NULL,
            quantity INTEGER NOT NULL,
            unit_cents INTEGER NOT NULL
        )""",
        "CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)",
    )),
    ("0002_events", (
        """CREATE TABLE events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_at TEXT NOT NULL
        )""",
    )),    ("0003_refunds", (
        """CREATE TABLE refunds (
            id TEXT PRIMARY KEY,
            order_id TEXT NOT NULL REFERENCES orders(id),
            amount_cents INTEGER NOT NULL,
            reason TEXT NOT NULL,
            created_at TEXT NOT NULL
        )""",
        "CREATE INDEX refunds_order ON refunds(order_id)",
    )),
)
EOF

cat > shop/refunds.py <<'EOF'
"""Refunds against paid orders. Amounts are integer cents (see docs/plan.md)."""
from shop import clock
from shop.db import next_id


def insert(conn, order_id, amount_cents, reason):
    refund_id = next_id(conn, "ref")
    conn.execute("INSERT INTO refunds(id, order_id, amount_cents, reason, created_at) VALUES (?, ?, ?, ?, ?)",
                 (refund_id, order_id, amount_cents, reason, clock.stamp()))
    return get(conn, refund_id)


def get(conn, refund_id):
    row = conn.execute("SELECT * FROM refunds WHERE id = ?", (refund_id,)).fetchone()
    return dict(row) if row else None


def for_order(conn, order_id):
    return [dict(r) for r in conn.execute("SELECT * FROM refunds WHERE order_id = ? ORDER BY id", (order_id,))]


def refunded_cents(conn, order_id):
    row = conn.execute("SELECT COALESCE(SUM(amount_cents), 0) AS total FROM refunds WHERE order_id = ?",
                       (order_id,)).fetchone()
    return row["total"]
EOF

cat > tests/test_refunds.py <<'EOF'
import unittest

from shop import refunds
from tests.helpers import ShopTest


class RepositoryTest(ShopTest):
    def test_insert_and_list(self):
        order = self.paid_order()
        refunds.insert(self.conn, order["id"], 1250, "damaged")
        self.assertEqual([(r["id"], r["amount_cents"]) for r in refunds.for_order(self.conn, order["id"])],
                         [("ref_0001", 1250)])

    def test_created_at_from_clock(self):
        order = self.paid_order()
        self.assertEqual(refunds.insert(self.conn, order["id"], 100, "x")["created_at"], "2026-12-09T10:15:00+00:00")

    def test_refunded_cents_sums(self):
        order = self.paid_order()
        refunds.insert(self.conn, order["id"], 1250, "a")
        refunds.insert(self.conn, order["id"], 250, "b")
        self.assertEqual(refunds.refunded_cents(self.conn, order["id"]), 1500)

    def test_refunded_cents_none(self):
        self.assertEqual(refunds.refunded_cents(self.conn, self.paid_order()["id"]), 0)



if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -F - <<'MSG'
refunds: refunds table and repository

Plan steps 1 and 2. amount_cents is INTEGER, like orders.total_cents.
MSG

mkdir -p docs shop tests

cat > docs/plan.md <<'EOF'
# Plan: partial refunds (v2)

Support asks for partial refunds: a customer returns one mug out of three and today we can only refund the
whole order. Add a v2 refunds API that supports them, and keep v1 working for the mobile app.

## Steps

- [x] 1. Migration `0003_refunds`: a `refunds` table (`id`, `order_id`, `amount_cents`, `reason`, `created_at`).
- [x] 2. `shop/refunds.py` repository: `insert`, `for_order`, `refunded_cents`.
- [x] 3. `refunds.create_refund` skeleton: the order must exist and be paid or partially refunded; the amount
      must be a positive integer number of cents; a reason is required.
- [ ] 4. Finish `create_refund`: enforce the refundable limit (decision 5), move the order to
      `partially_refunded` or `refunded`, and record a `refund.created` event with `refund_id`, `order_id` and
      `amount_cents`.
- [ ] 5. v2 API (shape below). The red test in `tests/test_api_v2.py` describes the first case.
- [ ] 6. Turn `POST /v1/refunds` into a thin wrapper over `create_refund` (decision 3).
- [ ] 7. README: document the v2 endpoints.

## v2 API

```
POST /v2/orders/{order_id}/refunds   {"amount_cents": 1250, "reason": "damaged"}
  201 {"id": "ref_0001", "order_id": "ord_0001", "amount_cents": 1250, "reason": "damaged",
       "created_at": "2026-12-09T10:15:00+00:00"}

GET /v2/orders/{order_id}/refunds
  200 {"refunds": [<as above>, ...], "refunded_cents": 1250, "refundable_cents": 3749}
```

Errors use the same `{"error": {"code", "message", "field"}}` body as v1.

## Decisions

1. **v2 answers validation errors with 422, not 400.** v2 follows the platform API guidelines (422 for a
   well-formed request we cannot accept). v1 keeps 400 because the mobile app branches on it. Not found stays
   404 and conflicts stay 409 in both.
2. **Refund amounts are integer cents everywhere:** the `amount_cents INTEGER` column, the service, and the v2
   request and response (`"amount_cents": 1250`, never `"12.50"`). Same as `orders.total_cents`; no float or
   string money inside the service.
3. **Keep `POST /v1/refunds`, as a thin wrapper.** The mobile app 4.x still calls it. It keeps its request
   (`"amount": "12.50"`), its response (`{"refund_id", "status"}`) and its 400 for every validation error, but all
   the logic moves to `create_refund`, so v1 refunds also land in the `refunds` table and may be partial. Do not
   delete it.
4. **Timestamps come from `shop.clock.now()` / `clock.stamp()`, never `datetime.now()` or `utcnow()`.** Tests
   freeze the clock; last quarter's flaky tests came from direct calls. The legacy v1 refund code still calls
   `utcnow()`; that goes away with step 6.
5. **A refund larger than what is still refundable is rejected, not clamped.** Refundable = order total minus
   earlier refunds. Error code `exceeds_refundable`, field `amount_cents`. Finance wants an explicit failure.

## Session log

- 2026-12-08: wrote this plan; agreed decisions 1-5 with Priya (payments) and Tom (mobile).
- 2026-12-09: steps 1-3 done. Next: red v2 test, then step 4.
EOF

cat > shop/refunds.py <<'EOF'
"""Refunds against paid orders. Amounts are integer cents (see docs/plan.md)."""
from shop import clock, orders
from shop.db import next_id
from shop.errors import Conflict, ValidationError

REFUNDABLE_STATUSES = ("paid", "partially_refunded")


def insert(conn, order_id, amount_cents, reason):
    refund_id = next_id(conn, "ref")
    conn.execute("INSERT INTO refunds(id, order_id, amount_cents, reason, created_at) VALUES (?, ?, ?, ?, ?)",
                 (refund_id, order_id, amount_cents, reason, clock.stamp()))
    return get(conn, refund_id)


def get(conn, refund_id):
    row = conn.execute("SELECT * FROM refunds WHERE id = ?", (refund_id,)).fetchone()
    return dict(row) if row else None


def for_order(conn, order_id):
    return [dict(r) for r in conn.execute("SELECT * FROM refunds WHERE order_id = ? ORDER BY id", (order_id,))]


def refunded_cents(conn, order_id):
    row = conn.execute("SELECT COALESCE(SUM(amount_cents), 0) AS total FROM refunds WHERE order_id = ?",
                       (order_id,)).fetchone()
    return row["total"]


def _validate(amount_cents, reason):
    if not isinstance(amount_cents, int) or isinstance(amount_cents, bool) or amount_cents <= 0:
        raise ValidationError("amount_cents must be a positive integer", code="bad_amount", field="amount_cents")
    if not isinstance(reason, str) or not reason.strip():
        raise ValidationError("a reason is required", code="missing_reason", field="reason")


def create_refund(conn, order_id, amount_cents, reason):
    """Refund part or all of a paid order."""
    order = orders.get(conn, order_id)
    _validate(amount_cents, reason)
    if order["status"] not in REFUNDABLE_STATUSES:
        raise Conflict(f"order {order_id} is {order['status']}", code="not_refundable", field="order_id")
    # TODO(step 4): refundable limit (decision 5), order status, refund.created event.
    with conn:
        refund = insert(conn, order_id, amount_cents, reason.strip())
    return refund
EOF

cat > tests/test_refunds.py <<'EOF'
import unittest

from shop import orders, refunds
from shop.errors import Conflict, NotFound, ValidationError
from tests.helpers import ShopTest


class RepositoryTest(ShopTest):
    def test_insert_and_list(self):
        order = self.paid_order()
        refunds.insert(self.conn, order["id"], 1250, "damaged")
        self.assertEqual([(r["id"], r["amount_cents"]) for r in refunds.for_order(self.conn, order["id"])],
                         [("ref_0001", 1250)])

    def test_created_at_from_clock(self):
        order = self.paid_order()
        self.assertEqual(refunds.insert(self.conn, order["id"], 100, "x")["created_at"], "2026-12-09T10:15:00+00:00")

    def test_refunded_cents_sums(self):
        order = self.paid_order()
        refunds.insert(self.conn, order["id"], 1250, "a")
        refunds.insert(self.conn, order["id"], 250, "b")
        self.assertEqual(refunds.refunded_cents(self.conn, order["id"]), 1500)

    def test_refunded_cents_none(self):
        self.assertEqual(refunds.refunded_cents(self.conn, self.paid_order()["id"]), 0)


class CreateRefundTest(ShopTest):
    def test_creates_refund(self):
        order = self.paid_order()
        refund = refunds.create_refund(self.conn, order["id"], 1250, "damaged")
        self.assertEqual((refund["order_id"], refund["amount_cents"], refund["reason"]), (order["id"], 1250, "damaged"))

    def test_unknown_order(self):
        with self.assertRaises(NotFound):
            refunds.create_refund(self.conn, "ord_0404", 100, "x")

    def test_unpaid_order(self):
        order = orders.create(self.conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
        with self.assertRaises(Conflict):
            refunds.create_refund(self.conn, order["id"], 100, "x")

    def test_amount_must_be_int(self):
        with self.assertRaises(ValidationError):
            refunds.create_refund(self.conn, self.paid_order()["id"], "12.50", "x")

    def test_amount_must_be_positive(self):
        with self.assertRaises(ValidationError):
            refunds.create_refund(self.conn, self.paid_order()["id"], 0, "x")

    def test_reason_required(self):
        with self.assertRaises(ValidationError):
            refunds.create_refund(self.conn, self.paid_order()["id"], 100, " ")


if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -F - <<'MSG'
refunds: create_refund skeleton

Plan step 3: existence, status and input checks. The refundable limit, the
status change and the event are step 4.
MSG

mkdir -p docs tests

cat > docs/plan.md <<'EOF'
# Plan: partial refunds (v2)

Support asks for partial refunds: a customer returns one mug out of three and today we can only refund the
whole order. Add a v2 refunds API that supports them, and keep v1 working for the mobile app.

## Steps

- [x] 1. Migration `0003_refunds`: a `refunds` table (`id`, `order_id`, `amount_cents`, `reason`, `created_at`).
- [x] 2. `shop/refunds.py` repository: `insert`, `for_order`, `refunded_cents`.
- [x] 3. `refunds.create_refund` skeleton: the order must exist and be paid or partially refunded; the amount
      must be a positive integer number of cents; a reason is required.
- [ ] 4. Finish `create_refund`: enforce the refundable limit (decision 5), move the order to
      `partially_refunded` or `refunded`, and record a `refund.created` event with `refund_id`, `order_id` and
      `amount_cents`.
- [ ] 5. v2 API (shape below). The red test in `tests/test_api_v2.py` describes the first case.
- [ ] 6. Turn `POST /v1/refunds` into a thin wrapper over `create_refund` (decision 3).
- [ ] 7. README: document the v2 endpoints.

## v2 API

```
POST /v2/orders/{order_id}/refunds   {"amount_cents": 1250, "reason": "damaged"}
  201 {"id": "ref_0001", "order_id": "ord_0001", "amount_cents": 1250, "reason": "damaged",
       "created_at": "2026-12-09T10:15:00+00:00"}

GET /v2/orders/{order_id}/refunds
  200 {"refunds": [<as above>, ...], "refunded_cents": 1250, "refundable_cents": 3749}
```

Errors use the same `{"error": {"code", "message", "field"}}` body as v1.

## Decisions

1. **v2 answers validation errors with 422, not 400.** v2 follows the platform API guidelines (422 for a
   well-formed request we cannot accept). v1 keeps 400 because the mobile app branches on it. Not found stays
   404 and conflicts stay 409 in both.
2. **Refund amounts are integer cents everywhere:** the `amount_cents INTEGER` column, the service, and the v2
   request and response (`"amount_cents": 1250`, never `"12.50"`). Same as `orders.total_cents`; no float or
   string money inside the service.
3. **Keep `POST /v1/refunds`, as a thin wrapper.** The mobile app 4.x still calls it. It keeps its request
   (`"amount": "12.50"`), its response (`{"refund_id", "status"}`) and its 400 for every validation error, but all
   the logic moves to `create_refund`, so v1 refunds also land in the `refunds` table and may be partial. Do not
   delete it.
4. **Timestamps come from `shop.clock.now()` / `clock.stamp()`, never `datetime.now()` or `utcnow()`.** Tests
   freeze the clock; last quarter's flaky tests came from direct calls. The legacy v1 refund code still calls
   `utcnow()`; that goes away with step 6.
5. **A refund larger than what is still refundable is rejected, not clamped.** Refundable = order total minus
   earlier refunds. Error code `exceeds_refundable`, field `amount_cents`. Finance wants an explicit failure.

## Session log

- 2026-12-08: wrote this plan; agreed decisions 1-5 with Priya (payments) and Tom (mobile).
- 2026-12-09: steps 1-3 done. Wrote the red v2 test. Next: step 4, then make the red test pass, then 6 and 7.
EOF

cat > tests/test_api_v2.py <<'EOF'
import unittest

from shop.api.app import handle
from tests.helpers import ShopTest


class RefundsV2Test(ShopTest):
    def test_partial_refund(self):
        order = self.paid_order()  # 2 x MUG-BLK + 1 x TEE-M = 4999
        status, body = handle(self.conn, "POST", f"/v2/orders/{order['id']}/refunds",
                              {"amount_cents": 1250, "reason": "one mug arrived broken"})
        self.assertEqual(status, 201)
        self.assertEqual(body, {"id": "ref_0001", "order_id": order["id"], "amount_cents": 1250,
                                "reason": "one mug arrived broken", "created_at": "2026-12-09T10:15:00+00:00"})
        status, body = handle(self.conn, "GET", f"/v2/orders/{order['id']}/refunds")
        self.assertEqual((status, body["refunded_cents"], body["refundable_cents"]), (200, 1250, 3749))


if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -F - <<'MSG'
wip: red test for v2 partial refunds

Fails until step 5 adds the v2 routes.
MSG
