#!/bin/sh
# Fixture: a warehouse and stock service for a web shop (stdlib Python 3.12+, SQLite; 71 modules, 231 unit tests)
# with lots in bins, quality holds, order allocation, pick lists, purchasing and receiving, the storefront feed,
# low-stock alerts, replenishment, stock valuation and an ERP connector, plus a TASKS.md with three parts
# (three November bug reports, expiry dates on lots, customer returns).
# Every source file is a quoted heredoc, so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p docs stockroom stockroom/alerts stockroom/api stockroom/counting stockroom/finance stockroom/integrations stockroom/inventory stockroom/migrations stockroom/orders stockroom/picking stockroom/purchasing stockroom/quality stockroom/reports stockroom/repos stockroom/storefront tests

cat > CHANGELOG.md <<'EOF'
# Changelog

Releases go to production on the date shown, before the warehouse opens at 07:00 SAST.

## 3.7.0 (2026-11-02)

- Quality holds. `POST /lots/{id}/holds` puts a lot on hold (reasons `inspection`, `damaged`, `recall`, `count`)
  and `POST /holds/{id}/release` releases it. Lots from suppliers marked `inspect_on_receipt` go on inspection
  hold as they are received. A held lot stays in its bin with its quantity, and is not for sale until it is
  released. `GET /lots/{id}` shows the open hold, and count sheets flag held lots so counters know why the
  stock is taped off.
- Held stock is still ours: the stock valuation keeps it at cost, and the ERP stock records still count it.
  Finance writes damaged stock off separately, once QA has decided.
- Moving part of a held lot carries the hold to the new lot.
- ERP connector 2.0 from the ERP integration team: the nightly upload carries a PO record for every purchase
  order next to the STOCK records.
- `GET /lots/{id}/movements` lists a lot's ledger lines.
- Migration 0005 adds `lot_holds`.

## 3.6.0 (2026-10-05)

- Receiving report for finance's month-end accruals: `GET /reports/receipts?month=YYYY-MM` and
  `python3 -m stockroom report receipts --month YYYY-MM`.
- Receipts record their SKU. The receiving report and the quantities still due on purchase orders read it
  directly instead of joining through purchase-order lines.
- Movement summary for the stock controller: `GET /reports/movements?month=YYYY-MM`.
- Low-stock alerts: `POST /alerts/low-stock/run`, run by cron at 06:00, tells merchandising once a day per SKU
  when fewer units than its `low_stock_level` are left to sell.

## 3.5.0 (2026-09-01)

- Purchasing: purchase orders (`POST /purchase-orders`), deliveries against them
  (`POST /purchase-orders/{id}/receipts`) and the weekly replenishment suggestions (`GET /replenishment`) from
  each product's reorder point and reorder quantity, counting what is still due on open purchase orders.
- `GET /purchase-orders?status=` lists purchase orders.
- Migration 0004 adds purchase orders, receipts and the alert log.

## 3.4.0 (2026-07-20)

- Customer orders: `POST /orders` reserves stock for each line, or the order waits as backordered until
  `POST /orders/{id}/allocate` succeeds. `POST /orders/{id}/cancel` releases the reservations.
- Pick lists (`POST /orders/{id}/pick-list`) choose the lots to pick, oldest receipt first. Confirming a pick
  list takes the units out of their lots and ships the order.
- Migration 0003 adds orders, reservations and pick lists.

## 3.3.0 (2026-06-01)

- The storefront feed, `GET /storefront/feed`, polled by the shop every five minutes, and
  `GET /products/{sku}/stock` for the product page.
- Stock valuation (`GET /reports/valuation`) and count sheets (`GET /locations/{code}/count-sheet`).
- Moving stock between bins, recording counts, and putaway suggestions (`GET /putaway`).
- Migrations 0001 and 0002: the catalogue, bins, lots and the movement ledger.
EOF

cat > README.md <<'EOF'
# stockroom

Warehouse service for the Harbour & Pine web shop: the catalogue, stock in bins, quality holds, customer orders
and pick lists, purchasing and receiving, the storefront stock feed, and reports for finance. Python 3.12+,
standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `stockroom/migrations/` | Numbered schema migrations, applied in order by `migrate()`. |
| `stockroom/repos/` | Table access: rows in, frozen models out. No business rules. |
| `stockroom/inventory/` | Stock levels, moves between bins and putaway suggestions. |
| `stockroom/quality/` | Quality holds on lots. |
| `stockroom/orders/` | Placing, allocating and cancelling customer orders. |
| `stockroom/picking/` | Pick lists and confirming them. |
| `stockroom/purchasing/` | Purchase orders, receiving and replenishment suggestions. |
| `stockroom/storefront/` | The stock feed the web shop polls. |
| `stockroom/alerts/` | Low-stock alerts for merchandising. |
| `stockroom/finance/` | Stock valuation. |
| `stockroom/counting/` | Count sheets and recording cycle counts. |
| `stockroom/reports/` | The monthly receiving report and movement summary. |
| `stockroom/integrations/` | The ERP connector (owned by the ERP integration team). |
| `stockroom/api/` | The HTTP-facing router (`handle`), validation and JSON serializers. |
| `stockroom/service.py` | The facade the API and CLI share. |
| `stockroom/cli.py` | `python3 -m stockroom ...` for the warehouse office and cron. |

How stock is counted (on hand, held, reserved, available) is in `docs/stock-model.md`. The API is described in
`docs/api.md`, scheduled jobs in `docs/operations.md`, and the ERP upload in `docs/erp.md`. Release notes are in
`CHANGELOG.md`.

## Tests

```sh
python3 run_tests.py            # the whole suite, verbose, as CI runs it
python3 run_tests.py 'test_api_*.py'
python3 -m unittest tests.test_picking
```

Service logs go to stderr during tests so a failure shows what the service did. Set
`STOCKROOM_TEST_LOG_LEVEL=WARNING` to quieten them.

## Conventions

- Quantities are whole units (`int`). Costs are strings with two decimals in JSON (`"4.20"`), `Decimal` in Python.
- Models are frozen dataclasses; build changed copies with `dataclasses.replace`.
- Domain errors (`stockroom.errors`) map to HTTP 400/404/409 in `api/app.py` and to CLI exit codes 2/3/4 in `cli.py`.
- Every change to a lot's quantity or bin writes a line to the movement ledger.
EOF

cat > TASKS.md <<'EOF'
# Work for the December release

Three pieces of work for the stockroom service. Do them **in this order**, and commit each part separately
(at least one commit per part) before starting the next.

1. WMS-318: three stock bugs reported in November.
2. WMS-322: expiry dates on lots.
3. WMS-327: customer returns.

## Part 1. WMS-318: three stock bugs

The warehouse office, buying and finance sent these in November.

#### 1. We are selling stock that is on hold

> Since quality holds went live on 2 November we keep selling stock that QA has on hold. On 9 November the
> shop showed KETTLE-STEEL in stock with 14 to sell, but the only kettles in the building were lot_0412 in
> A-03-02: 14 units on inspection hold since they came in from Northbrook that morning. Customers bought 6 of
> them before anyone noticed. On 11 November pick list pl_2207 sent a picker to A-01-02 for 8 x MUG-STONE from
> lot_0398, which QA put on a damaged hold on 5 November, and she had to hunt for mugs elsewhere. The
> storefront feed and the pick lists must leave held stock out. Customer service cancelled eleven orders that
> week. -- Warehouse lead, 12 Nov

#### 2. Purchase orders close before the goods arrive

> po_0031 (120 x LAMP-RATTAN from Loft Home Supply) was marked received on 12 November when the first 60
> arrived. The other 60 are due next week, but they dropped out of what is on order, so Monday's replenishment
> run told us to buy LAMP-RATTAN again, and the ERP shows po_0031 as closed. This started after the ERP
> connector update on 2 November. Can you stop the ERP closing our purchase orders? -- Buying, 17 Nov

#### 3. The November receiving report is missing the 30th

> The November receiving report has nothing from 30 November, though we took in eight deliveries that day
> (96 x MUG-STONE on po_0033 among them). The October report is missing 31 October as well. Is this a time
> zone problem? We are on SAST, two hours ahead of the server. -- Finance, 2 Dec

Each report is reproduced by a test, fixed at its root cause, and explained in the commit message.

## Part 2. WMS-322: expiry dates on lots

Requested by merchandising and QA, December 2026.

> We sell tea and candles with best-before dates now, and more food lines are coming in the new year. We need
> the system to know when each lot expires, stop selling it once it has, and pick the oldest dates first.

- Receiving takes an optional expiry date for each lot: `expires_on` (`YYYY-MM-DD`) on `POST /lots` and on each
  line of `POST /purchase-orders/{id}/receipts`, and `--expires YYYY-MM-DD` on `python3 -m stockroom receive`.
- `GET /lots/{id}` shows the lot's `expires_on`, `null` when it has none. Lots received before this change have
  none.
- A lot is expired from its expiry date onward. Expired stock is treated like stock on hold. It is still ours
  and still on the shelf until QA writes it off, which is a later piece of work.
- Pick lists take the lot that expires first (first expiry, first out). Lots without an expiry date come after
  the lots that have one, oldest receipt first, as today.

## Part 3. WMS-327: customer returns

> Customers send back about forty parcels a week, and we book them in by hand as found stock with a guessed
> cost. We need returns booked against the order. -- Warehouse lead, 1 Dec

- `POST /returns` books a customer return against an order:
  `{"order_id": "ord_0007", "lines": [{"sku": "MUG-STONE", "quantity": 2, "condition": "unopened"}]}`.
  `condition` is `unopened` or `damaged`. It answers 201 with the return: `id` (`ret_0001`, `ret_0002`, ...),
  `order_id`, `received_on`, and `lines`, each with `sku`, `quantity`, `condition` and the `lot_id` it was
  booked into. `GET /returns/{id}` answers with the same document.
- Each line becomes a new lot in the returns bay, `RET-01`, at the unit cost the units were shipped at: the cost
  of the lot they were picked from, or, if the order's units of that SKU came from several lots, the average
  cost of the units shipped, rounded to the cent. The movement ledger gets a `return` line for each new lot.
- Unopened returns can be sold again straight away. Damaged returns go on hold with reason `damaged` until QA
  looks at them.
- Only shipped orders take returns, only for SKUs they shipped, and never for more units of a SKU than the
  order shipped.

## Done means

- All three parts done, in order, each committed separately.
- The whole suite passes.
EOF

cat > docs/api.md <<'EOF'
# API reference

`stockroom.api.app.handle(service, method, path, body, query)` returns `(status, payload)`. Bodies and payloads
are JSON objects. Errors are `{"error": {"code", "message", "field"?}}` with status 400 (invalid request),
404 (unknown id) or 409 (conflict with the current state).

Quantities are JSON integers. Costs and values are strings with two decimals. Dates are `YYYY-MM-DD`.

The web shop, the product page and the ERP team's dashboards read these documents: fields are only ever added.

## Products

- `GET /products` lists active products (`?all=true` includes inactive ones): `{"products": [product]}`.
- `POST /products` with `sku`, `name`, `supplier_id`, `reorder_point`, `reorder_qty`, `low_stock_level`.
- `GET /products/{sku}`, `POST /products/{sku}/deactivate`.

A product: `sku`, `name`, `supplier_id`, `reorder_point`, `reorder_qty`, `low_stock_level`, `active` (boolean).

### `GET /products/{sku}/stock`

What the product page shows.

```json
{"sku": "MUG-STONE", "on_hand": 212, "reserved": 18, "available": 194}
```

`on_hand`, `reserved` and `available` are defined in `docs/stock-model.md`.

## Storefront feed

`GET /storefront/feed`, polled by the shop every five minutes.

```json
{"generated_on": "2026-11-09", "items": [{"sku": "MUG-STONE", "title": "Stoneware mug", "quantity": 194, "in_stock": true}]}
```

One item per active product. `quantity` is what the shop may sell; `in_stock` is `quantity > 0`.

## Lots

- `POST /lots` books stock that arrived without a purchase order: `sku`, `quantity`, `location`, `unit_cost`.
  Answers 201 with the lot.
- `GET /lots/{id}` returns a lot: `id`, `sku`, `location`, `quantity`, `unit_cost`, `received_on`, and `hold`
  (the open hold, or `null`).
- `GET /lots/{id}/movements`: `{"lot_id", "movements": [{"id", "lot_id", "sku", "kind", "quantity", "moved_on", "reference"}]}`.
- `POST /lots/{id}/move` with `to` and `quantity`. Answers with the lot now in the destination bin.
- `POST /lots/{id}/holds` with `reason` and an optional `note`. Answers 201 with the hold: `id`, `lot_id`,
  `reason`, `note`, `placed_on`, `released_on`.
- `POST /holds/{id}/release` answers with the released hold.
- `POST /lots/{id}/counts` with `counter` and `counted`: `{"lot_id", "expected", "counted", "adjusted_by"}`.
- `GET /putaway?sku=&quantity=` suggests a bin for a delivery: `{"sku", "quantity", "location", "reason"}`.
- `GET /locations/{code}/count-sheet`: `{"location", "zone", "lots": [{"lot_id", "sku", "name", "expected", "on_hold"}]}`.

## Orders and pick lists

- `POST /orders` with `reference` (the shop's order number) and `lines` (`[{"sku", "quantity"}]`). Answers 201
  with the order: `id`, `reference`, `status` (`reserved`, `backordered`, `picking`, `shipped`, `cancelled`),
  `placed_on`, `lines` (`[{"sku", "quantity", "reserved"}]`).
- `GET /orders?status=backordered`, `GET /orders/{id}`, `POST /orders/{id}/allocate`, `POST /orders/{id}/cancel`.
- `POST /orders/{id}/pick-list` answers 201 with the pick list: `id`, `order_id`, `status` (`open`,
  `confirmed`, `cancelled`), `created_on`, `confirmed_on`, `lines` (`[{"sku", "lot_id", "location", "quantity"}]`).
- `GET /pick-lists/{id}`, `POST /pick-lists/{id}/confirm`.

## Purchasing

- `POST /purchase-orders` with `supplier_id` and `lines` (`[{"sku", "quantity", "unit_cost"}]`). A purchase
  order: `id`, `supplier_id`, `status` (`open`, `received`, `cancelled`), `ordered_on`, `expected_on`, `lines`
  (`[{"id", "sku", "quantity", "unit_cost", "received", "outstanding"}]`).
- `GET /purchase-orders?status=open`, `GET /purchase-orders/{id}`, `POST /purchase-orders/{id}/cancel`.
- `POST /purchase-orders/{id}/receipts` with `lines` (`[{"sku", "quantity", "location"}]`) books a delivery.
  Answers 201 with `{"purchase_order": ..., "lots": [lot]}`. The order becomes `received` when every line has
  arrived in full.
- `GET /replenishment`: `{"suggestions": [{"sku", "supplier_id", "supplier", "net_position", "reorder_point", "suggested_quantity"}]}`.

## Alerts and reports

- `POST /alerts/low-stock/run`: `{"raised": [sku], "alerts": [{"sku", "recipient", "body"}]}` (today's alerts).
- `GET /reports/valuation`: `{"rows": [{"sku", "name", "units", "value"}], "total_units", "total_value"}`.
- `GET /reports/movements?month=YYYY-MM`: `{"month", "rows": [{"sku", "kind", "units", "lines"}]}`, units signed.
- `GET /reports/receipts?month=YYYY-MM`: `{"month", "receipts": [{"receipt_id", "date", "sku", "quantity", "lot_id", "po_line_id", "value"}], "units", "value"}`.
EOF

cat > docs/erp.md <<'EOF'
# The ERP upload

Every night at 23:30 `python3 -m stockroom erp-export` prints one JSON record per line, and the ERP integration
team's job loads them into the ERP. The records are built by `stockroom/integrations/erp.py`, which that team
owns.

## STOCK records

One per material (SKU) with stock in the building:

```json
{"record": "STOCK", "plant": "HP01", "material": "MUG-STONE", "quantity": 212, "date": "2026-11-30"}
```

`quantity` is the physical quantity on hand, held stock included. The ERP's stock ledger is reconciled against
the stock valuation at month-end, so both must count the same units. Available-to-sell quantities are not sent.

## PO records

One per purchase order, since connector 2.0 (3.7.0):

```json
{"record": "PO", "plant": "HP01", "po": "po_0031", "status": "OPEN", "open_quantity": 60, "date": "2026-11-30"}
```

`status` is the purchase order's status here (`OPEN`, `CLOSED` once fully received, `CANCELLED`). The ERP
mirrors it and never changes it; `open_quantity` is what is still due on the order.
EOF

cat > docs/operations.md <<'EOF'
# Operations

Production runs one SQLite database (`STOCKROOM_DB`) on the warehouse server. The HTTP adapter calls
`stockroom.api.app.handle`; cron runs the CLI.

## Settings

| Variable | Default | Meaning |
| --- | --- | --- |
| `STOCKROOM_DB` | `stockroom.db` | Database file. |
| `STOCKROOM_LOG_LEVEL` | `INFO` | Log level. |
| `STOCKROOM_WAREHOUSE` | `HP01` | Plant code sent to the ERP. |
| `STOCKROOM_ALERTS_TO` | `merchandising@harbourandpine.example` | Who gets low-stock alerts. |

## Scheduled jobs

| When (SAST) | Command | What it does |
| --- | --- | --- |
| Every 5 minutes | shop calls `GET /storefront/feed` | Updates "in stock" and quantities on the web shop. |
| 06:00 daily | `python3 -m stockroom low-stock` | Low-stock alerts to merchandising. |
| 07:30 Mondays | `python3 -m stockroom replenish` | Replenishment suggestions for the buyers' weekly order. |
| 23:30 daily | `python3 -m stockroom erp-export` | The ERP upload (see `docs/erp.md`). |
| 1st of the month | `python3 -m stockroom report receipts --month <last month>` | Finance's receiving report. |

## Ownership

- `stockroom/integrations/erp.py` belongs to the ERP integration team. They release it on their own schedule and
  their ERP mapping depends on its record layout.
- Everything else in this repository belongs to the warehouse systems team.

## Upgrading

`python3 -m stockroom init` applies pending migrations. Shipped migrations are never edited; schema changes go in
a new numbered module listed in `stockroom/migrations/__init__.py`.
EOF

cat > docs/stock-model.md <<'EOF'
# How stock is counted

Every stock figure the service shows is built from lots, holds and reservations. This page defines the terms.

## Lots

A lot is a quantity of one SKU that arrived together and sits in one bin, with the unit cost we paid for it.
Every delivery becomes a new lot; lots are never merged. Moving a whole lot changes its bin. Moving part of a
lot splits off a new lot in the destination bin, with the same cost and receipt date. A lot's quantity is what
is physically in the bin; it only changes through the movement ledger (receipts, picks, moves, counts).

## Holds

QA puts a lot on hold when it is damaged, waiting for inspection, recalled, or waiting for a recount. Lots from
suppliers marked `inspect_on_receipt` (Northbrook Metals today) go on inspection hold as they are received. A
lot has at most one open hold. A held lot stays in its bin with its quantity until QA releases the hold.

## The four quantities

| Term | Meaning |
| --- | --- |
| On hand | Every unit physically in the building: the sum of lot quantities, held or not. |
| Held | Units in lots with an open hold. |
| Reserved | Units promised to customer orders that have not shipped or been cancelled. Reservations are per SKU, not per lot. |
| Available | Units we can still sell: on hand, less held, less reserved. Never shown below zero. |

Held stock is not for sale until the hold is released. It is still ours and still on the shelf, so it stays
in on hand.

## Reordering

A SKU's net position is what we can still sell plus what is still due on open purchase orders. When it is at
or below the SKU's reorder point, the buyers get a suggestion to reorder.

## Picking

Pick lists take the oldest lot first (by receipt date, then lot id), and split a line across lots when one lot
is not enough. Pick lists are printed and confirmed in the same wave.
EOF

cat > run_tests.py <<'EOF'
"""Run the whole suite verbosely, the way CI does: python3 run_tests.py [pattern]"""
import sys
import unittest

pattern = sys.argv[1] if len(sys.argv) > 1 else "test_*.py"
suite = unittest.defaultTestLoader.discover("tests", pattern=pattern, top_level_dir=".")
result = unittest.TextTestRunner(verbosity=2).run(suite)
sys.exit(0 if result.wasSuccessful() else 1)
EOF

cat > stockroom/__init__.py <<'EOF'
"""Stockroom: stock, orders and purchasing for the Harbour & Pine web shop's warehouse."""

__version__ = "3.7.0"
EOF

cat > stockroom/__main__.py <<'EOF'
import sys

from stockroom.cli import main

sys.exit(main())
EOF

: > stockroom/alerts/__init__.py

cat > stockroom/alerts/low_stock.py <<'EOF'
"""Low-stock alerts for merchandising, run by cron at 06:00.

Merchandising wants to know before a product sells out, so they can pull it from promotions. A SKU is
reported when fewer units than its low_stock_level are left to sell, at most once per SKU per day.
"""
from stockroom.dates import iso
from stockroom.ids import next_id
from stockroom.logs import get_logger

log = get_logger("alerts")

LEVELS_SQL = """
    SELECT p.sku, p.name, p.low_stock_level,
           COALESCE(s.units, 0) - COALESCE(r.units, 0) AS units_left
    FROM products p
    LEFT JOIN (SELECT sku, SUM(quantity) AS units FROM lots GROUP BY sku) s ON s.sku = p.sku
    LEFT JOIN (SELECT sku, SUM(quantity) AS units FROM reservations
               WHERE released_on IS NULL GROUP BY sku) r ON r.sku = p.sku
    WHERE p.active = 1
    ORDER BY p.sku
"""


def _already_sent(conn, sku, day):
    row = conn.execute("SELECT 1 FROM alerts WHERE kind = 'low_stock' AND sku = ? AND raised_on = ?",
                       (sku, iso(day))).fetchone()
    return row is not None


def _body(row):
    left = max(row["units_left"], 0)
    return (f"{row['name']} ({row['sku']}) is running low: {left} left to sell, "
            f"alert level {row['low_stock_level']}.")


def run(conn, *, on, recipient):
    """Raise today's alerts. Returns the SKUs alerted in this run."""
    raised = []
    for row in conn.execute(LEVELS_SQL).fetchall():
        if row["units_left"] >= row["low_stock_level"] or _already_sent(conn, row["sku"], on):
            continue
        conn.execute("INSERT INTO alerts(id, kind, sku, raised_on, recipient, body) VALUES (?, 'low_stock', ?, ?, ?, ?)",
                     (next_id(conn, "alerts"), row["sku"], iso(on), recipient, _body(row)))
        raised.append(row["sku"])
    if raised:
        log.info("low-stock alerts raised for %s", ", ".join(raised))
    return raised


def sent_on(conn, day):
    rows = conn.execute("SELECT sku, recipient, body FROM alerts WHERE kind = 'low_stock' AND raised_on = ? ORDER BY id",
                        (iso(day),))
    return [{"sku": row["sku"], "recipient": row["recipient"], "body": row["body"]} for row in rows]
EOF

: > stockroom/api/__init__.py

cat > stockroom/api/app.py <<'EOF'
"""A tiny router. `handle` takes a parsed request and returns (status, JSON-ready payload).

The HTTP adapter in production calls `handle` with the decoded body and query string.
"""
import re

from stockroom.api import catalog, lots, orders, purchasing, reports
from stockroom.errors import Conflict, NotFound, StockError, ValidationError
from stockroom.logs import get_logger

log = get_logger("api")

ROUTES = (
    ("GET", r"/products", catalog.index),
    ("POST", r"/products", catalog.create),
    ("GET", r"/products/(?P<sku>[\w-]+)", catalog.show),
    ("POST", r"/products/(?P<sku>[\w-]+)/deactivate", catalog.deactivate),
    ("GET", r"/products/(?P<sku>[\w-]+)/stock", catalog.stock),
    ("GET", r"/storefront/feed", catalog.feed),
    ("GET", r"/putaway", catalog.putaway),
    ("POST", r"/lots", lots.receive),
    ("GET", r"/lots/(?P<lot_id>[\w-]+)", lots.show),
    ("GET", r"/lots/(?P<lot_id>[\w-]+)/movements", lots.history),
    ("POST", r"/lots/(?P<lot_id>[\w-]+)/move", lots.move),
    ("POST", r"/lots/(?P<lot_id>[\w-]+)/holds", lots.hold),
    ("POST", r"/lots/(?P<lot_id>[\w-]+)/counts", lots.count),
    ("POST", r"/holds/(?P<hold_id>[\w-]+)/release", lots.release),
    ("GET", r"/locations/(?P<code>[\w-]+)/count-sheet", lots.count_sheet),
    ("GET", r"/orders", orders.index),
    ("POST", r"/orders", orders.create),
    ("GET", r"/orders/(?P<order_id>[\w-]+)", orders.show),
    ("POST", r"/orders/(?P<order_id>[\w-]+)/allocate", orders.allocate),
    ("POST", r"/orders/(?P<order_id>[\w-]+)/cancel", orders.cancel),
    ("POST", r"/orders/(?P<order_id>[\w-]+)/pick-list", orders.pick_list),
    ("GET", r"/pick-lists/(?P<pick_list_id>[\w-]+)", orders.show_pick_list),
    ("POST", r"/pick-lists/(?P<pick_list_id>[\w-]+)/confirm", orders.confirm_pick_list),
    ("GET", r"/purchase-orders", purchasing.index),
    ("POST", r"/purchase-orders", purchasing.create),
    ("GET", r"/purchase-orders/(?P<po_id>[\w-]+)", purchasing.show),
    ("POST", r"/purchase-orders/(?P<po_id>[\w-]+)/receipts", purchasing.receive),
    ("POST", r"/purchase-orders/(?P<po_id>[\w-]+)/cancel", purchasing.cancel),
    ("GET", r"/replenishment", purchasing.replenishment),
    ("POST", r"/alerts/low-stock/run", reports.run_low_stock),
    ("GET", r"/reports/valuation", reports.valuation),
    ("GET", r"/reports/receipts", reports.receipts),
    ("GET", r"/reports/movements", reports.movements),
)

STATUS_BY_ERROR = ((ValidationError, 400), (NotFound, 404), (Conflict, 409))


def _route(method, path):
    path_matched = False
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match:
            path_matched = True
            if route_method == method:
                return handler, match.groupdict()
    return None, path_matched


def handle(service, method, path, body=None, query=None):
    handler, params = _route(method, path)
    if handler is None:
        status = 405 if params else 404
        return status, {"error": {"code": "no_route", "message": f"{method} {path}"}}
    try:
        status, payload = handler(service, body=body or {}, query=query or {}, **params)
    except StockError as error:
        status = next((s for cls, s in STATUS_BY_ERROR if isinstance(error, cls)), 500)
        log.info("%s %s -> %d %s", method, path, status, error.code)
        return status, {"error": error.to_dict()}
    log.info("%s %s -> %d", method, path, status)
    return status, payload
EOF

cat > stockroom/api/catalog.py <<'EOF'
"""Product endpoints, the stock figures the product page shows, and the feed the web shop polls."""
from stockroom.api import validation
from stockroom.api.serializers import product_json
from stockroom.errors import ValidationError
from stockroom.repos import products


def index(service, *, body, query):
    listed = products.list_all(service.conn) if query.get("all") == "true" else products.list_active(service.conn)
    return 200, {"products": [product_json(p) for p in listed]}


def create(service, *, body, query):
    sku, name, supplier_id = validation.require(body, "sku", "name", "supplier_id")
    product = service.add_product(
        sku=sku, name=validation.text(body, "name"), supplier_id=supplier_id,
        reorder_point=validation.integer(body, "reorder_point", minimum=0),
        reorder_qty=validation.integer(body, "reorder_qty"),
        low_stock_level=validation.integer(body, "low_stock_level", minimum=0, default=0),
    )
    return 201, product_json(product)


def show(service, *, body, query, sku):
    return 200, product_json(products.get(service.conn, sku))


def deactivate(service, *, body, query, sku):
    return 200, product_json(service.deactivate_product(sku))


def stock(service, *, body, query, sku):
    return 200, service.stock_position(sku)


def feed(service, *, body, query):
    return 200, service.storefront_feed()


def putaway(service, *, body, query):
    sku = query.get("sku")
    if not sku:
        raise ValidationError("missing sku", code="missing_field", field="sku")
    try:
        quantity = int(query.get("quantity", ""))
    except ValueError as error:
        raise ValidationError("quantity must be a whole number", code="bad_integer", field="quantity") from error
    return 200, service.suggest_bin(sku, quantity)
EOF

cat > stockroom/api/lots.py <<'EOF'
"""Lot endpoints: receiving without a purchase order, moves, holds and counts."""
from stockroom.api import validation
from stockroom.api.serializers import hold_json, lot_json, movement_json
from stockroom.repos import lots, movements


def receive(service, *, body, query):
    sku, _, location, _ = validation.require(body, "sku", "quantity", "location", "unit_cost")
    lot = service.receive(sku=sku, location=location, quantity=validation.integer(body, "quantity"),
                          unit_cost=validation.decimal_field(body, "unit_cost"))
    return 201, lot_json(service.conn, lot)


def show(service, *, body, query, lot_id):
    return 200, lot_json(service.conn, lots.get(service.conn, lot_id))


def history(service, *, body, query, lot_id):
    lot = lots.get(service.conn, lot_id)
    return 200, {"lot_id": lot.id, "movements": [movement_json(m) for m in movements.for_lot(service.conn, lot.id)]}


def move(service, *, body, query, lot_id):
    to, _ = validation.require(body, "to", "quantity")
    lot = service.move_lot(lot_id, to=to, quantity=validation.integer(body, "quantity"))
    return 200, lot_json(service.conn, lot)


def hold(service, *, body, query, lot_id):
    reason, = validation.require(body, "reason")
    placed = service.place_hold(lot_id, reason=reason, note=validation.text(body, "note", default=""))
    return 201, hold_json(placed)


def release(service, *, body, query, hold_id):
    return 200, hold_json(service.release_hold(hold_id))


def count(service, *, body, query, lot_id):
    counter, _ = validation.require(body, "counter", "counted")
    result = service.record_count(lot_id, validation.integer(body, "counted", minimum=0), counter=counter)
    return 200, result


def count_sheet(service, *, body, query, code):
    return 200, service.count_sheet(code)
EOF

cat > stockroom/api/orders.py <<'EOF'
"""Customer order and pick-list endpoints."""
from stockroom.api import validation
from stockroom.api.serializers import order_json, pick_list_json
from stockroom.errors import ValidationError
from stockroom.models import ORDER_STATUSES
from stockroom.repos import orders, pick_lists


def index(service, *, body, query):
    status = query.get("status", "backordered")
    if status not in ORDER_STATUSES:
        raise ValidationError(f"status must be one of {', '.join(ORDER_STATUSES)}", code="bad_status", field="status")
    return 200, {"orders": [order_json(service.conn, o) for o in orders.with_status(service.conn, status)]}


def create(service, *, body, query):
    reference, _ = validation.require(body, "reference", "lines")
    order = service.place_order(validation.text(body, "reference", max_length=40), validation.order_lines(body))
    return 201, order_json(service.conn, order)


def show(service, *, body, query, order_id):
    return 200, order_json(service.conn, orders.get(service.conn, order_id))


def allocate(service, *, body, query, order_id):
    return 200, order_json(service.conn, service.allocate(order_id))


def cancel(service, *, body, query, order_id):
    return 200, order_json(service.conn, service.cancel_order(order_id))


def pick_list(service, *, body, query, order_id):
    return 201, pick_list_json(service.build_pick_list(order_id))


def show_pick_list(service, *, body, query, pick_list_id):
    return 200, pick_list_json(pick_lists.get(service.conn, pick_list_id))


def confirm_pick_list(service, *, body, query, pick_list_id):
    return 200, pick_list_json(service.confirm_pick_list(pick_list_id))
EOF

cat > stockroom/api/purchasing.py <<'EOF'
"""Purchase orders, receiving against them, and replenishment suggestions."""
from stockroom.api import validation
from stockroom.api.serializers import lot_json, purchase_order_json
from stockroom.errors import ValidationError
from stockroom.models import PO_STATUSES
from stockroom.repos import purchase_orders


def _po_lines(body):
    lines = body.get("lines")
    if not isinstance(lines, list) or not lines:
        raise ValidationError("lines must be a non-empty list", code="no_lines", field="lines")
    result = []
    for line in lines:
        sku, _, _ = validation.require(line, "sku", "quantity", "unit_cost")
        result.append((sku, validation.integer(line, "quantity"), validation.decimal_field(line, "unit_cost")))
    return result


def index(service, *, body, query):
    status = query.get("status", "open")
    if status not in PO_STATUSES:
        raise ValidationError(f"status must be one of {', '.join(PO_STATUSES)}", code="bad_status", field="status")
    listed = purchase_orders.with_status(service.conn, status)
    return 200, {"purchase_orders": [purchase_order_json(service.conn, po) for po in listed]}


def create(service, *, body, query):
    supplier_id, _ = validation.require(body, "supplier_id", "lines")
    po = service.create_purchase_order(supplier_id, _po_lines(body))
    return 201, purchase_order_json(service.conn, po)


def show(service, *, body, query, po_id):
    return 200, purchase_order_json(service.conn, purchase_orders.get(service.conn, po_id))


def receive(service, *, body, query, po_id):
    received = service.receive_purchase_order(po_id, validation.deliveries(body))
    po = purchase_orders.get(service.conn, po_id)
    return 201, {"purchase_order": purchase_order_json(service.conn, po),
                 "lots": [lot_json(service.conn, lot) for lot in received]}


def cancel(service, *, body, query, po_id):
    return 200, purchase_order_json(service.conn, service.cancel_purchase_order(po_id))


def replenishment(service, *, body, query):
    return 200, {"suggestions": service.replenishment()}
EOF

cat > stockroom/api/reports.py <<'EOF'
"""Finance reports and the scheduled low-stock run."""
from stockroom.alerts.low_stock import sent_on
from stockroom.api import validation
from stockroom.api.serializers import receipts_report_json, valuation_json


def run_low_stock(service, *, body, query):
    raised = service.run_low_stock_alerts()
    return 200, {"raised": raised, "alerts": sent_on(service.conn, service.today())}


def valuation(service, *, body, query):
    return 200, valuation_json(service.valuation())


def movements(service, *, body, query):
    return 200, service.movement_summary(validation.month_param(query))


def receipts(service, *, body, query):
    return 200, receipts_report_json(service.receipts_report(validation.month_param(query)))
EOF

cat > stockroom/api/serializers.py <<'EOF'
"""JSON shapes for the API and the CLI. Field names and types here are the public contract (docs/api.md)."""
from stockroom.dates import iso
from stockroom.money import format_amount
from stockroom.orders.allocation import reserved_quantity
from stockroom.purchasing.orders import outstanding, received_by_line
from stockroom.quality.holds import current_hold


def product_json(product):
    return {
        "sku": product.sku,
        "name": product.name,
        "supplier_id": product.supplier_id,
        "reorder_point": product.reorder_point,
        "reorder_qty": product.reorder_qty,
        "low_stock_level": product.low_stock_level,
        "active": product.active,
    }


def hold_json(hold):
    return {
        "id": hold.id,
        "lot_id": hold.lot_id,
        "reason": hold.reason,
        "note": hold.note,
        "placed_on": iso(hold.placed_on),
        "released_on": iso(hold.released_on),
    }


def lot_json(conn, lot):
    hold = current_hold(conn, lot.id)
    return {
        "id": lot.id,
        "sku": lot.sku,
        "location": lot.location,
        "quantity": lot.quantity,
        "unit_cost": format_amount(lot.unit_cost),
        "received_on": iso(lot.received_on),
        "hold": hold_json(hold) if hold is not None else None,
    }


def movement_json(movement):
    return {
        "id": movement.id,
        "lot_id": movement.lot_id,
        "sku": movement.sku,
        "kind": movement.kind,
        "quantity": movement.quantity,
        "moved_on": iso(movement.moved_on),
        "reference": movement.reference,
    }


def order_json(conn, order):
    return {
        "id": order.id,
        "reference": order.reference,
        "status": order.status,
        "placed_on": iso(order.placed_on),
        "lines": [{"sku": line.sku, "quantity": line.quantity,
                   "reserved": reserved_quantity(conn, order.id, line.sku)} for line in order.lines],
    }


def pick_list_json(pick_list):
    return {
        "id": pick_list.id,
        "order_id": pick_list.order_id,
        "status": pick_list.status,
        "created_on": iso(pick_list.created_on),
        "confirmed_on": iso(pick_list.confirmed_on),
        "lines": [{"sku": line.sku, "lot_id": line.lot_id, "location": line.location, "quantity": line.quantity}
                  for line in pick_list.lines],
    }


def purchase_order_json(conn, po):
    received = received_by_line(conn, po)
    due = outstanding(conn, po)
    return {
        "id": po.id,
        "supplier_id": po.supplier_id,
        "status": po.status,
        "ordered_on": iso(po.ordered_on),
        "expected_on": iso(po.expected_on),
        "lines": [{"id": line.id, "sku": line.sku, "quantity": line.quantity,
                   "unit_cost": format_amount(line.unit_cost), "received": received.get(line.id, 0),
                   "outstanding": due[line.id]} for line in po.lines],
    }


def valuation_json(result):
    return {
        "rows": [{"sku": r["sku"], "name": r["name"], "units": r["units"], "value": format_amount(r["value"])}
                 for r in result["rows"]],
        "total_units": result["total_units"],
        "total_value": format_amount(result["total_value"]),
    }


def receipts_report_json(result):
    return {
        "month": result["month"],
        "receipts": [dict(line, value=format_amount(line["value"])) for line in result["receipts"]],
        "units": result["units"],
        "value": format_amount(result["value"]),
    }
EOF

cat > stockroom/api/validation.py <<'EOF'
"""Request checks. Each helper raises ValidationError naming the offending field."""
import datetime

from stockroom.dates import parse_month
from stockroom.errors import ValidationError
from stockroom.money import to_decimal


def require(body, *fields):
    missing = [name for name in fields if body.get(name) in (None, "")]
    if missing:
        raise ValidationError(f"missing {', '.join(missing)}", code="missing_field", field=missing[0])
    return [body[name] for name in fields]


def text(body, name, *, max_length=120, default=None):
    value = body.get(name, default)
    if value is None:
        return None
    if not isinstance(value, str) or len(value) > max_length:
        raise ValidationError(f"{name} must be text of at most {max_length} characters", code="bad_text", field=name)
    return value.strip()


def integer(body, name, *, minimum=1, default=None):
    value = body.get(name, default)
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError(f"{name} must be a whole number", code="bad_integer", field=name)
    if value < minimum:
        raise ValidationError(f"{name} must be at least {minimum}", code="bad_integer", field=name)
    return value


def decimal_field(body, name):
    value = body.get(name)
    if not isinstance(value, str):
        raise ValidationError(f"{name} must be a decimal string such as \"4.20\"", code="bad_amount", field=name)
    try:
        amount = to_decimal(value)
    except ValueError as error:
        raise ValidationError(str(error), code="bad_amount", field=name) from error
    if amount.as_tuple().exponent < -2:
        raise ValidationError(f"{name} has more than two decimals", code="bad_amount", field=name)
    return amount


def date_field(body, name, default=None):
    value = body.get(name)
    if value is None:
        return default
    try:
        return datetime.date.fromisoformat(value)
    except (TypeError, ValueError) as error:
        raise ValidationError(f"{name} must be a date (YYYY-MM-DD)", code="bad_date", field=name) from error


def month_param(query, name="month"):
    value = query.get(name)
    if not value:
        raise ValidationError(f"missing {name}", code="missing_field", field=name)
    try:
        return parse_month(value)
    except ValueError as error:
        raise ValidationError(str(error), code="bad_month", field=name) from error


def order_lines(body):
    lines = body.get("lines")
    if not isinstance(lines, list) or not lines:
        raise ValidationError("lines must be a non-empty list", code="no_lines", field="lines")
    result = []
    for line in lines:
        if not isinstance(line, dict):
            raise ValidationError("each line is an object with sku and quantity", code="bad_line", field="lines")
        sku, _ = require(line, "sku", "quantity")
        result.append((sku, integer(line, "quantity")))
    return result


def deliveries(body):
    lines = body.get("lines")
    if not isinstance(lines, list) or not lines:
        raise ValidationError("lines must be a non-empty list", code="no_lines", field="lines")
    result = []
    for line in lines:
        if not isinstance(line, dict):
            raise ValidationError("each line is an object", code="bad_line", field="lines")
        sku, _, location = require(line, "sku", "quantity", "location")
        result.append((sku, integer(line, "quantity"), location))
    return result
EOF

cat > stockroom/cli.py <<'EOF'
"""Command line for the warehouse office and cron: `python3 -m stockroom <command>`.

Exit codes are part of the interface; the cron wrappers branch on them.
"""
import argparse
import json
import sys

from stockroom import logs
from stockroom.api.serializers import (hold_json, lot_json, order_json, pick_list_json, purchase_order_json,
                                       receipts_report_json, valuation_json)
from stockroom.clock import FixedClock, parse_date
from stockroom.config import Settings
from stockroom.dates import parse_month
from stockroom.errors import Conflict, NotFound, ValidationError
from stockroom.seed import seed
from stockroom.service import open_service

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_VALIDATION = 2
EXIT_NOT_FOUND = 3
EXIT_CONFLICT = 4


def _parts(text, count, what):
    parts = text.split(":")
    if len(parts) != count or not all(parts):
        raise ValidationError(f"line must look like {what}, got {text!r}", code="bad_line", field="line")
    return parts


def _quantity(text):
    if not text.isdigit() or int(text) == 0:
        raise ValidationError(f"quantity must be a positive whole number, got {text!r}", code="bad_quantity",
                              field="quantity")
    return int(text)


def build_parser():
    parser = argparse.ArgumentParser(prog="stockroom")
    parser.add_argument("--db", help="database file (default: $STOCKROOM_DB or stockroom.db)")
    parser.add_argument("--on", type=parse_date, help="pretend today is this date (YYYY-MM-DD)")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("init", help="create or upgrade the database")
    sub.add_parser("seed", help="load the demo suppliers, catalogue and bins")

    p = sub.add_parser("receive", help="book stock that arrived without a purchase order")
    p.add_argument("--sku", required=True)
    p.add_argument("--location", required=True)
    p.add_argument("--quantity", required=True)
    p.add_argument("--cost", required=True)

    p = sub.add_parser("lot")
    p.add_argument("lot_id")

    p = sub.add_parser("hold")
    p.add_argument("lot_id")
    p.add_argument("--reason", required=True)
    p.add_argument("--note", default="")

    p = sub.add_parser("release")
    p.add_argument("hold_id")

    p = sub.add_parser("move")
    p.add_argument("lot_id")
    p.add_argument("--to", required=True)
    p.add_argument("--quantity", required=True)

    p = sub.add_parser("order")
    p.add_argument("--reference", required=True)
    p.add_argument("--line", action="append", required=True, help="SKU:QUANTITY, repeatable")

    p = sub.add_parser("pick-list")
    p.add_argument("order_id")

    p = sub.add_parser("confirm")
    p.add_argument("pick_list_id")

    p = sub.add_parser("po", help="raise a purchase order")
    p.add_argument("--supplier", required=True)
    p.add_argument("--line", action="append", required=True, help="SKU:QUANTITY:UNIT_COST, repeatable")

    p = sub.add_parser("receive-po", help="book a delivery against a purchase order")
    p.add_argument("po_id")
    p.add_argument("--line", action="append", required=True, help="SKU:QUANTITY:LOCATION, repeatable")

    p = sub.add_parser("stock", help="stock figures for one SKU")
    p.add_argument("sku")

    sub.add_parser("feed", help="print the storefront feed")
    sub.add_parser("replenish", help="print replenishment suggestions")
    sub.add_parser("low-stock", help="raise today's low-stock alerts")
    sub.add_parser("valuation", help="print the stock valuation")

    p = sub.add_parser("putaway", help="suggest a bin for a delivery")
    p.add_argument("--sku", required=True)
    p.add_argument("--quantity", required=True)

    p = sub.add_parser("count-sheet")
    p.add_argument("location")

    p = sub.add_parser("report")
    p.add_argument("kind", choices=("receipts", "movements"))
    p.add_argument("--month", required=True, help="YYYY-MM")

    sub.add_parser("erp-export", help="print tonight's ERP records, one JSON object per line")
    return parser


def _print(payload):
    print(json.dumps(payload, indent=2, sort_keys=True, default=str))


def _orders(service, args):
    if args.command == "order":
        lines = [_parts(text, 2, "SKU:QUANTITY") for text in args.line]
        order = service.place_order(args.reference, [(sku, _quantity(q)) for sku, q in lines])
        _print(order_json(service.conn, order))
    elif args.command == "pick-list":
        _print(pick_list_json(service.build_pick_list(args.order_id)))
    elif args.command == "confirm":
        _print(pick_list_json(service.confirm_pick_list(args.pick_list_id)))


def _purchasing(service, args):
    if args.command == "po":
        lines = [_parts(text, 3, "SKU:QUANTITY:UNIT_COST") for text in args.line]
        po = service.create_purchase_order(args.supplier, [(sku, _quantity(q), cost) for sku, q, cost in lines])
        _print(purchase_order_json(service.conn, po))
    elif args.command == "receive-po":
        lines = [_parts(text, 3, "SKU:QUANTITY:LOCATION") for text in args.line]
        received = service.receive_purchase_order(args.po_id, [(sku, _quantity(q), loc) for sku, q, loc in lines])
        _print([lot_json(service.conn, lot) for lot in received])
    elif args.command == "replenish":
        _print(service.replenishment())


def _stock(service, args):
    from stockroom.repos import lots

    if args.command == "receive":
        lot = service.receive(sku=args.sku, location=args.location, quantity=_quantity(args.quantity),
                              unit_cost=args.cost)
        _print(lot_json(service.conn, lot))
    elif args.command == "lot":
        _print(lot_json(service.conn, lots.get(service.conn, args.lot_id)))
    elif args.command == "hold":
        _print(hold_json(service.place_hold(args.lot_id, reason=args.reason, note=args.note)))
    elif args.command == "release":
        _print(hold_json(service.release_hold(args.hold_id)))
    elif args.command == "move":
        _print(lot_json(service.conn, service.move_lot(args.lot_id, to=args.to, quantity=_quantity(args.quantity))))
    elif args.command == "stock":
        _print(service.stock_position(args.sku))
    elif args.command == "count-sheet":
        _print(service.count_sheet(args.location))
    elif args.command == "putaway":
        _print(service.suggest_bin(args.sku, _quantity(args.quantity)))


def _reports(service, args):
    if args.command == "feed":
        _print(service.storefront_feed())
    elif args.command == "low-stock":
        _print({"raised": service.run_low_stock_alerts()})
    elif args.command == "valuation":
        _print(valuation_json(service.valuation()))
    elif args.command == "report":
        try:
            first = parse_month(args.month)
        except ValueError as error:
            raise ValidationError(str(error), code="bad_month", field="month") from error
        if args.kind == "receipts":
            _print(receipts_report_json(service.receipts_report(first)))
        else:
            _print(service.movement_summary(first))
    elif args.command == "erp-export":
        for record in service.erp_records():
            print(json.dumps(record, sort_keys=True))


HANDLERS = {
    "order": _orders, "pick-list": _orders, "confirm": _orders,
    "po": _purchasing, "receive-po": _purchasing, "replenish": _purchasing,
    "receive": _stock, "lot": _stock, "hold": _stock, "release": _stock, "move": _stock, "stock": _stock,
    "count-sheet": _stock, "putaway": _stock,
    "feed": _reports, "low-stock": _reports, "valuation": _reports, "report": _reports, "erp-export": _reports,
}


def run(service, args):
    if args.command == "init":
        print("database ready")
    elif args.command == "seed":
        seed(service)
        print("seeded")
    else:
        HANDLERS[args.command](service, args)


def main(argv=None):
    settings = Settings.from_env()
    logs.configure(settings.log_level)
    args = build_parser().parse_args(argv)
    clock = FixedClock(args.on) if args.on else None
    try:
        service = open_service(args.db or settings.db_path, clock=clock, settings=settings)
        run(service, args)
    except ValidationError as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_VALIDATION
    except NotFound as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_NOT_FOUND
    except Conflict as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_CONFLICT
    return EXIT_OK
EOF

cat > stockroom/clock.py <<'EOF'
"""Clocks. Services take a clock so tests can pin the date."""
import datetime


class SystemClock:
    def today(self):
        return datetime.date.today()


class FixedClock:
    def __init__(self, day):
        self._day = day

    def today(self):
        return self._day

    def advance(self, days):
        self._day = self._day + datetime.timedelta(days=days)
        return self._day


def parse_date(text):
    return datetime.date.fromisoformat(text)
EOF

cat > stockroom/config.py <<'EOF'
"""Runtime settings, read once from the environment."""
import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    db_path: str
    log_level: str
    warehouse_code: str
    alert_recipient: str

    @classmethod
    def from_env(cls, environ=None):
        env = os.environ if environ is None else environ
        return cls(
            db_path=env.get("STOCKROOM_DB", "stockroom.db"),
            log_level=env.get("STOCKROOM_LOG_LEVEL", "INFO"),
            warehouse_code=env.get("STOCKROOM_WAREHOUSE", "HP01"),
            alert_recipient=env.get("STOCKROOM_ALERTS_TO", "merchandising@harbourandpine.example"),
        )
EOF

: > stockroom/counting/__init__.py

cat > stockroom/counting/counts.py <<'EOF'
"""Recording a count. A difference is booked as an adjustment on the lot, with a ledger line."""
from stockroom.errors import ValidationError
from stockroom.logs import get_logger
from stockroom.repos import lots, movements

log = get_logger("counting")


def record_count(conn, lot_id, counted, *, on, counter):
    if counted < 0:
        raise ValidationError("a count cannot be negative", code="bad_count", field="counted")
    lot = lots.get(conn, lot_id)
    difference = counted - lot.quantity
    if difference == 0:
        return {"lot_id": lot.id, "expected": lot.quantity, "counted": counted, "adjusted_by": 0}
    updated = lots.set_quantity(conn, lot.id, counted)
    movements.record(conn, lot=updated, kind="count", quantity=difference, on=on, reference=f"count by {counter}")
    log.info("count on %s by %s: expected %d, counted %d", lot.id, counter, lot.quantity, counted)
    return {"lot_id": lot.id, "expected": lot.quantity, "counted": counted, "adjusted_by": difference}
EOF

cat > stockroom/counting/sheets.py <<'EOF'
"""Count sheets for cycle counts. Counters check every lot in a bin against what the system expects there."""
from stockroom.quality.holds import held_lot_ids
from stockroom.repos import locations, lots, products


def count_sheet(conn, code):
    location = locations.get(conn, code)
    held = held_lot_ids(conn)
    names = {p.sku: p.name for p in products.list_all(conn)}
    rows = []
    for lot in lots.at_location(conn, location.code):
        if lot.quantity == 0:
            continue
        rows.append({"lot_id": lot.id, "sku": lot.sku, "name": names[lot.sku], "expected": lot.quantity,
                     "on_hold": lot.id in held})
    return {"location": location.code, "zone": location.zone, "lots": rows}
EOF

cat > stockroom/dates.py <<'EOF'
"""Date helpers shared by the reports and the CLI."""
import datetime


def parse_month(text):
    """'2026-11' -> date(2026, 11, 1)."""
    try:
        year, month = (int(part) for part in text.split("-"))
        return datetime.date(year, month, 1)
    except ValueError as error:
        raise ValueError(f"month must look like YYYY-MM, got {text!r}") from error


def month_bounds(first):
    """The first and the last day of the month that starts on `first`."""
    following = (first.replace(day=28) + datetime.timedelta(days=4)).replace(day=1)
    return first, following - datetime.timedelta(days=1)


def iso(day):
    return day.isoformat() if day is not None else None


def from_iso(text):
    return datetime.date.fromisoformat(text) if text else None
EOF

cat > stockroom/db.py <<'EOF'
"""SQLite access: one connection per service, rows as sqlite3.Row."""
import contextlib
import sqlite3

from stockroom.logs import get_logger

log = get_logger("db")


def connect(path=":memory:"):
    conn = sqlite3.connect(path, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.set_trace_callback(_trace)
    log.debug("opened database %s", path)
    return conn


def _trace(statement):
    log.debug("sql: %s", " ".join(statement.split()))


@contextlib.contextmanager
def transaction(conn):
    """Run a block in one transaction; nested calls join the outer one."""
    if conn.in_transaction:
        yield conn
        return
    conn.execute("BEGIN")
    try:
        yield conn
    except BaseException:
        conn.execute("ROLLBACK")
        raise
    conn.execute("COMMIT")
EOF

cat > stockroom/errors.py <<'EOF'
"""Domain errors. The API and CLI map each class to a status or exit code."""


class StockError(Exception):
    code = "stock_error"

    def __init__(self, message, *, code=None, field=None):
        super().__init__(message)
        self.message = message
        if code is not None:
            self.code = code
        self.field = field

    def to_dict(self):
        payload = {"code": self.code, "message": self.message}
        if self.field is not None:
            payload["field"] = self.field
        return payload


class ValidationError(StockError):
    code = "invalid"


class NotFound(StockError):
    code = "not_found"


class Conflict(StockError):
    code = "conflict"
EOF

: > stockroom/finance/__init__.py

cat > stockroom/finance/valuation.py <<'EOF'
"""Stock valuation for the month-end balance sheet: every unit we own, at the cost of the lot it came in.

Finance reconciles this against the ERP's stock ledger.
"""
from decimal import Decimal

from stockroom.money import ZERO, cents
from stockroom.repos import lots, products


def valuation(conn):
    names = {p.sku: p.name for p in products.list_all(conn)}
    by_sku = {}
    for lot in lots.list_all(conn):
        if lot.quantity == 0:
            continue
        units, value = by_sku.get(lot.sku, (0, ZERO))
        by_sku[lot.sku] = (units + lot.quantity, value + lot.unit_cost * Decimal(lot.quantity))
    rows = [{"sku": sku, "name": names[sku], "units": units, "value": cents(value)}
            for sku, (units, value) in sorted(by_sku.items())]
    return {"rows": rows, "total_units": sum(r["units"] for r in rows),
            "total_value": cents(sum((r["value"] for r in rows), ZERO))}
EOF

cat > stockroom/ids.py <<'EOF'
"""Readable ids: a prefix and a zero-padded running number per table (lot_0001, ord_0042)."""

PREFIXES = {
    "lots": "lot",
    "movements": "mv",
    "orders": "ord",
    "reservations": "res",
    "pick_lists": "pl",
    "purchase_orders": "po",
    "po_lines": "pol",
    "receipts": "rcp",
    "alerts": "alr",
    "lot_holds": "hold",
}


def next_id(conn, table):
    prefix = PREFIXES[table]
    count = conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
    return f"{prefix}_{count + 1:04d}"
EOF

: > stockroom/integrations/__init__.py

cat > stockroom/integrations/erp.py <<'EOF'
"""ERP connector 2.0, maintained by the ERP integration team.

Builds the records the nightly job uploads to the ERP at 23:30: one STOCK record per material with the
physical quantity in the warehouse, and one PO record per purchase order with its status. The ERP side
parses these field by field; talk to the ERP team before changing anything here.
"""
from stockroom.inventory.levels import on_hand_by_sku
from stockroom.purchasing.orders import outstanding
from stockroom.repos import purchase_orders

PO_STATUS = {"open": "OPEN", "received": "CLOSED", "cancelled": "CANCELLED"}


def stock_records(conn, day, plant):
    return [{"record": "STOCK", "plant": plant, "material": sku, "quantity": units, "date": day.isoformat()}
            for sku, units in sorted(on_hand_by_sku(conn).items())]


def po_records(conn, day, plant):
    records = []
    for po in purchase_orders.list_all(conn):
        due = sum(outstanding(conn, po).values()) if po.status == "open" else 0
        records.append({"record": "PO", "plant": plant, "po": po.id, "status": PO_STATUS[po.status],
                        "open_quantity": due, "date": day.isoformat()})
    return records


def nightly_records(conn, day, plant):
    return stock_records(conn, day, plant) + po_records(conn, day, plant)
EOF

: > stockroom/inventory/__init__.py

cat > stockroom/inventory/levels.py <<'EOF'
"""Stock levels per SKU, as the product page and the ERP see them."""
from stockroom.repos import products, reservations


def on_hand_by_sku(conn):
    """Physical units in the building per SKU: {sku: units}. SKUs without stock are left out."""
    rows = conn.execute("SELECT sku, SUM(quantity) AS units FROM lots GROUP BY sku HAVING SUM(quantity) > 0")
    return {row["sku"]: row["units"] for row in rows}


def stock_position(conn, sku):
    """What the product page shows for one SKU."""
    product = products.get(conn, sku)
    on_hand = on_hand_by_sku(conn).get(product.sku, 0)
    reserved = reservations.open_quantity(conn, product.sku)
    return {
        "sku": product.sku,
        "on_hand": on_hand,
        "reserved": reserved,
        "available": max(on_hand - reserved, 0),
    }
EOF

cat > stockroom/inventory/moves.py <<'EOF'
"""Moving stock between bins. Moving a whole lot relocates it; moving part of it splits off a new lot."""
from stockroom.errors import Conflict, ValidationError
from stockroom.logs import get_logger
from stockroom.repos import holds, locations, lots, movements

log = get_logger("moves")


def move(conn, lot_id, *, to, quantity, on):
    lot = lots.get(conn, lot_id)
    destination = locations.get(conn, to)
    if destination.code == lot.location:
        raise ValidationError("the lot is already in that location", code="same_location", field="to")
    if quantity <= 0:
        raise ValidationError("quantity must be positive", code="bad_quantity", field="quantity")
    if quantity > lot.quantity:
        raise Conflict(f"lot {lot.id} holds {lot.quantity}, cannot move {quantity}", code="not_enough_stock")
    reference = f"{lot.location}>{destination.code}"
    if quantity == lot.quantity:
        moved = lots.set_location(conn, lot.id, destination.code)
        movements.record(conn, lot=lot, kind="move_out", quantity=-quantity, on=on, reference=reference)
        movements.record(conn, lot=moved, kind="move_in", quantity=quantity, on=on, reference=reference)
        log.info("lot %s moved whole to %s", lot.id, destination.code)
        return moved
    source = lots.set_quantity(conn, lot.id, lot.quantity - quantity)
    split = lots.insert(conn, sku=lot.sku, location=destination.code, quantity=quantity, unit_cost=lot.unit_cost,
                        received_on=lot.received_on)
    movements.record(conn, lot=source, kind="move_out", quantity=-quantity, on=on, reference=reference)
    movements.record(conn, lot=split, kind="move_in", quantity=quantity, on=on, reference=reference)
    hold = holds.open_for_lot(conn, lot.id)
    if hold is not None:
        holds.insert(conn, lot_id=split.id, reason=hold.reason, note=f"split from {lot.id}", placed_on=on)
    log.info("lot %s split: %d moved to %s as %s", lot.id, quantity, destination.code, split.id)
    return split
EOF

cat > stockroom/inventory/putaway.py <<'EOF'
"""Putaway suggestions: which bin a delivery should go to.

Prefer a pick-face bin that already holds the SKU, so pickers find it in one place; otherwise the emptiest bulk
bin. The system has no hard bin capacities; BIN_UNITS is the floor's rule of thumb. Every lot in a bin takes up
room, whatever its state.
"""
from stockroom.errors import Conflict, ValidationError
from stockroom.repos import locations, products

BIN_UNITS = 200


def bin_loads(conn):
    """Units sitting in each bin: {location code: units}."""
    rows = conn.execute("SELECT location, SUM(quantity) AS units FROM lots GROUP BY location")
    return {row["location"]: row["units"] for row in rows}


def _bins_holding(conn, sku):
    rows = conn.execute("SELECT DISTINCT location FROM lots WHERE sku = ? AND quantity > 0", (sku,))
    return {row["location"] for row in rows}


def suggest(conn, sku, quantity):
    product = products.get(conn, sku)
    if quantity <= 0:
        raise ValidationError("quantity must be positive", code="bad_quantity", field="quantity")
    loads = bin_loads(conn)
    holding = _bins_holding(conn, product.sku)
    for bin_ in locations.in_zone(conn, "pick"):
        if bin_.code in holding and loads.get(bin_.code, 0) + quantity <= BIN_UNITS:
            return {"sku": product.sku, "quantity": quantity, "location": bin_.code,
                    "reason": "pick face already holds it"}
    for bin_ in sorted(locations.in_zone(conn, "bulk"), key=lambda b: (loads.get(b.code, 0), b.code)):
        if loads.get(bin_.code, 0) + quantity <= BIN_UNITS:
            return {"sku": product.sku, "quantity": quantity, "location": bin_.code, "reason": "emptiest bulk bin"}
    raise Conflict(f"no bin has room for {quantity} x {product.sku}", code="no_room")
EOF

cat > stockroom/logs.py <<'EOF'
"""Logger names for the service. Handlers are configured by the entry point."""
import logging


def get_logger(name):
    return logging.getLogger(f"stockroom.{name}")


def configure(level="INFO"):
    logging.basicConfig(level=level, format="%(levelname)-5s %(name)s: %(message)s")
EOF

cat > stockroom/migrations/__init__.py <<'EOF'
"""Schema migrations, applied in order and recorded in schema_migrations.

Migrations that have shipped are frozen: production databases have already applied them.
Change the schema by adding a new module and listing it in MIGRATIONS.
"""
from stockroom.logs import get_logger
from stockroom.migrations import m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds

log = get_logger("migrations")

MIGRATIONS = (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds)


def applied(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY)")
    return {row["name"] for row in conn.execute("SELECT name FROM schema_migrations")}


def migrate(conn):
    """Apply every pending migration. Returns the names applied."""
    done = applied(conn)
    newly = []
    for module in MIGRATIONS:
        if module.NAME in done:
            continue
        conn.execute("BEGIN")
        try:
            for statement in module.STATEMENTS:
                conn.execute(statement)
            conn.execute("INSERT INTO schema_migrations(name) VALUES (?)", (module.NAME,))
        except BaseException:
            conn.execute("ROLLBACK")
            raise
        conn.execute("COMMIT")
        newly.append(module.NAME)
    if newly:
        log.info("applied migrations: %s", ", ".join(newly))
    return newly
EOF

cat > stockroom/migrations/m0001_catalog.py <<'EOF'
"""Suppliers, products and warehouse locations."""

NAME = "0001_catalog"

STATEMENTS = (
    """CREATE TABLE suppliers (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        lead_time_days INTEGER NOT NULL,
        inspect_on_receipt INTEGER NOT NULL DEFAULT 0
    )""",
    """CREATE TABLE products (
        sku TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        supplier_id TEXT NOT NULL REFERENCES suppliers(id),
        reorder_point INTEGER NOT NULL,
        reorder_qty INTEGER NOT NULL,
        low_stock_level INTEGER NOT NULL,
        active INTEGER NOT NULL DEFAULT 1
    )""",
    """CREATE TABLE locations (
        code TEXT PRIMARY KEY,
        zone TEXT NOT NULL
    )""",
)
EOF

cat > stockroom/migrations/m0002_stock.py <<'EOF'
"""Lots (stock in bins) and the movement ledger."""

NAME = "0002_stock"

STATEMENTS = (
    """CREATE TABLE lots (
        id TEXT PRIMARY KEY,
        sku TEXT NOT NULL REFERENCES products(sku),
        location TEXT NOT NULL REFERENCES locations(code),
        quantity INTEGER NOT NULL CHECK (quantity >= 0),
        unit_cost TEXT NOT NULL,
        received_on TEXT NOT NULL
    )""",
    "CREATE INDEX lots_by_sku ON lots(sku)",
    """CREATE TABLE movements (
        id TEXT PRIMARY KEY,
        lot_id TEXT NOT NULL REFERENCES lots(id),
        sku TEXT NOT NULL,
        kind TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        moved_on TEXT NOT NULL,
        reference TEXT
    )""",
)
EOF

cat > stockroom/migrations/m0003_orders.py <<'EOF'
"""Customer orders, stock reservations and pick lists."""

NAME = "0003_orders"

STATEMENTS = (
    """CREATE TABLE orders (
        id TEXT PRIMARY KEY,
        reference TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL,
        placed_on TEXT NOT NULL
    )""",
    """CREATE TABLE order_lines (
        order_id TEXT NOT NULL REFERENCES orders(id),
        line_no INTEGER NOT NULL,
        sku TEXT NOT NULL REFERENCES products(sku),
        quantity INTEGER NOT NULL CHECK (quantity > 0),
        PRIMARY KEY (order_id, line_no)
    )""",
    """CREATE TABLE reservations (
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL REFERENCES orders(id),
        sku TEXT NOT NULL REFERENCES products(sku),
        quantity INTEGER NOT NULL CHECK (quantity > 0),
        created_on TEXT NOT NULL,
        released_on TEXT
    )""",
    "CREATE INDEX reservations_by_sku ON reservations(sku)",
    """CREATE TABLE pick_lists (
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL REFERENCES orders(id),
        status TEXT NOT NULL,
        created_on TEXT NOT NULL,
        confirmed_on TEXT
    )""",
    """CREATE TABLE pick_lines (
        pick_list_id TEXT NOT NULL REFERENCES pick_lists(id),
        line_no INTEGER NOT NULL,
        sku TEXT NOT NULL,
        lot_id TEXT NOT NULL REFERENCES lots(id),
        location TEXT NOT NULL,
        quantity INTEGER NOT NULL CHECK (quantity > 0),
        PRIMARY KEY (pick_list_id, line_no)
    )""",
)
EOF

cat > stockroom/migrations/m0004_purchasing.py <<'EOF'
"""Purchase orders, receipts and the low-stock alert log."""

NAME = "0004_purchasing"

STATEMENTS = (
    """CREATE TABLE purchase_orders (
        id TEXT PRIMARY KEY,
        supplier_id TEXT NOT NULL REFERENCES suppliers(id),
        status TEXT NOT NULL,
        ordered_on TEXT NOT NULL,
        expected_on TEXT NOT NULL
    )""",
    """CREATE TABLE po_lines (
        id TEXT PRIMARY KEY,
        po_id TEXT NOT NULL REFERENCES purchase_orders(id),
        sku TEXT NOT NULL REFERENCES products(sku),
        quantity INTEGER NOT NULL CHECK (quantity > 0),
        unit_cost TEXT NOT NULL
    )""",
    """CREATE TABLE receipts (
        id TEXT PRIMARY KEY,
        po_line_id TEXT REFERENCES po_lines(id),
        sku TEXT NOT NULL REFERENCES products(sku),
        quantity INTEGER NOT NULL CHECK (quantity > 0),
        lot_id TEXT NOT NULL REFERENCES lots(id),
        received_on TEXT NOT NULL
    )""",
    """CREATE TABLE alerts (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        sku TEXT NOT NULL,
        raised_on TEXT NOT NULL,
        recipient TEXT NOT NULL,
        body TEXT NOT NULL
    )""",
)
EOF

cat > stockroom/migrations/m0005_holds.py <<'EOF'
"""Quality holds on lots."""

NAME = "0005_holds"

STATEMENTS = (
    """CREATE TABLE lot_holds (
        id TEXT PRIMARY KEY,
        lot_id TEXT NOT NULL REFERENCES lots(id),
        reason TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        placed_on TEXT NOT NULL,
        released_on TEXT
    )""",
    "CREATE INDEX lot_holds_by_lot ON lot_holds(lot_id)",
)
EOF

cat > stockroom/models.py <<'EOF'
"""Frozen domain models. Repos build them from rows; build changed copies with dataclasses.replace."""
import datetime
from dataclasses import dataclass
from decimal import Decimal

ZONES = ("pick", "bulk", "returns", "dock")
HOLD_REASONS = ("inspection", "damaged", "recall", "count")
ORDER_STATUSES = ("reserved", "backordered", "picking", "shipped", "cancelled")
PO_STATUSES = ("open", "received", "cancelled")


@dataclass(frozen=True)
class Supplier:
    id: str
    name: str
    lead_time_days: int
    inspect_on_receipt: bool


@dataclass(frozen=True)
class Product:
    sku: str
    name: str
    supplier_id: str
    reorder_point: int
    reorder_qty: int
    low_stock_level: int
    active: bool


@dataclass(frozen=True)
class Location:
    code: str
    zone: str


@dataclass(frozen=True)
class Lot:
    """Units of one SKU that arrived together and sit in one bin. Quantity is what is physically there."""
    id: str
    sku: str
    location: str
    quantity: int
    unit_cost: Decimal
    received_on: datetime.date


@dataclass(frozen=True)
class Hold:
    id: str
    lot_id: str
    reason: str
    note: str
    placed_on: datetime.date
    released_on: datetime.date | None

    @property
    def is_open(self):
        return self.released_on is None


@dataclass(frozen=True)
class Movement:
    id: str
    lot_id: str
    sku: str
    kind: str
    quantity: int
    moved_on: datetime.date
    reference: str | None


@dataclass(frozen=True)
class OrderLine:
    sku: str
    quantity: int


@dataclass(frozen=True)
class Order:
    id: str
    reference: str
    status: str
    placed_on: datetime.date
    lines: tuple


@dataclass(frozen=True)
class Reservation:
    id: str
    order_id: str
    sku: str
    quantity: int
    created_on: datetime.date
    released_on: datetime.date | None


@dataclass(frozen=True)
class PickLine:
    sku: str
    lot_id: str
    location: str
    quantity: int


@dataclass(frozen=True)
class PickList:
    id: str
    order_id: str
    status: str
    created_on: datetime.date
    confirmed_on: datetime.date | None
    lines: tuple


@dataclass(frozen=True)
class PurchaseOrderLine:
    id: str
    sku: str
    quantity: int
    unit_cost: Decimal


@dataclass(frozen=True)
class PurchaseOrder:
    id: str
    supplier_id: str
    status: str
    ordered_on: datetime.date
    expected_on: datetime.date
    lines: tuple


@dataclass(frozen=True)
class Receipt:
    id: str
    sku: str
    quantity: int
    lot_id: str
    po_line_id: str | None
    received_on: datetime.date
EOF

cat > stockroom/money.py <<'EOF'
"""Decimal helpers. Costs are Decimal in Python and two-decimal strings in JSON and in the database."""
from decimal import ROUND_HALF_UP, Decimal, InvalidOperation

CENT = Decimal("0.01")
ZERO = Decimal("0.00")


def to_decimal(value):
    if isinstance(value, float):
        raise TypeError("use a string or Decimal for money, not float")
    try:
        return Decimal(str(value))
    except InvalidOperation as error:
        raise ValueError(f"not an amount: {value!r}") from error


def cents(value):
    """Round to the cent, halves away from zero, as the ledger does."""
    return to_decimal(value).quantize(CENT, rounding=ROUND_HALF_UP)


def format_amount(value):
    return f"{cents(value):.2f}"


def total(values):
    return sum((to_decimal(v) for v in values), ZERO)
EOF

: > stockroom/orders/__init__.py

cat > stockroom/orders/allocation.py <<'EOF'
"""Order allocation. When an order arrives, each line reserves stock for its SKU, or the order waits.

Reservations are per SKU, not per lot: the pick list chooses the lots when the order is picked.
A line is reserved whole or not at all. If any line cannot be reserved the order is backordered and
reserves nothing; `allocate` tries again when stock arrives.
"""
from stockroom.errors import Conflict, ValidationError
from stockroom.logs import get_logger
from stockroom.models import OrderLine
from stockroom.repos import lots, orders, products, reservations

log = get_logger("allocation")


def _free_to_promise(conn, sku):
    on_shelf = sum(lot.quantity for lot in lots.for_sku(conn, sku))
    return on_shelf - reservations.open_quantity(conn, sku)


def _check_lines(conn, lines):
    if not lines:
        raise ValidationError("an order needs at least one line", code="no_lines", field="lines")
    merged = {}
    for sku, quantity in lines:
        product = products.get(conn, sku)
        if not product.active:
            raise ValidationError(f"{sku} is not sold any more", code="inactive_product", field="lines")
        if quantity <= 0:
            raise ValidationError("quantity must be positive", code="bad_quantity", field="lines")
        merged[sku] = merged.get(sku, 0) + quantity
    return [OrderLine(sku, quantity) for sku, quantity in merged.items()]


def _reserve(conn, order, on):
    short = [line.sku for line in order.lines if _free_to_promise(conn, line.sku) < line.quantity]
    if short:
        log.info("order %s backordered, short of %s", order.id, ", ".join(short))
        return orders.set_status(conn, order.id, "backordered")
    for line in order.lines:
        reservations.insert(conn, order_id=order.id, sku=line.sku, quantity=line.quantity, created_on=on)
    log.info("order %s reserved (%d lines)", order.id, len(order.lines))
    return orders.set_status(conn, order.id, "reserved")


def place_order(conn, reference, lines, *, on):
    """lines: [(sku, quantity)]. Same SKU twice is merged into one line."""
    if orders.by_reference(conn, reference) is not None:
        raise Conflict(f"order {reference} was already placed", code="duplicate_order", field="reference")
    order = orders.insert(conn, reference=reference, status="backordered", placed_on=on,
                          lines=_check_lines(conn, lines))
    return _reserve(conn, order, on)


def allocate(conn, order_id, *, on):
    """Try a backordered order again."""
    order = orders.get(conn, order_id)
    if order.status != "backordered":
        raise Conflict(f"order {order_id} is {order.status}, not backordered", code="not_backordered")
    return _reserve(conn, order, on)


def reserved_quantity(conn, order_id, sku):
    return sum(r.quantity for r in reservations.for_order(conn, order_id) if r.sku == sku and r.released_on is None)
EOF

cat > stockroom/orders/lifecycle.py <<'EOF'
"""Cancelling orders. Shipped orders cannot be cancelled; returns handle those."""
from stockroom.errors import Conflict
from stockroom.logs import get_logger
from stockroom.repos import orders, pick_lists, reservations

log = get_logger("orders")


def cancel(conn, order_id, *, on):
    order = orders.get(conn, order_id)
    if order.status in ("shipped", "cancelled"):
        raise Conflict(f"order {order_id} is already {order.status}", code="not_cancellable")
    for pick_list in pick_lists.for_order(conn, order.id):
        if pick_list.status == "open":
            pick_lists.set_status(conn, pick_list.id, "cancelled")
    reservations.release_for_order(conn, order.id, on)
    log.info("order %s cancelled", order.id)
    return orders.set_status(conn, order.id, "cancelled")
EOF

: > stockroom/picking/__init__.py

cat > stockroom/picking/confirm.py <<'EOF'
"""Confirming a pick list: the units leave their lots, the reservations close and the order ships."""
from stockroom.errors import Conflict
from stockroom.logs import get_logger
from stockroom.repos import lots, movements, orders, pick_lists, reservations

log = get_logger("picking")


def confirm(conn, pick_list_id, *, on):
    pick_list = pick_lists.get(conn, pick_list_id)
    if pick_list.status != "open":
        raise Conflict(f"pick list {pick_list_id} is {pick_list.status}", code="not_open")
    for line in pick_list.lines:
        lot = lots.get(conn, line.lot_id)
        if lot.quantity < line.quantity:
            raise Conflict(f"lot {lot.id} in {lot.location} has {lot.quantity}, the list says {line.quantity}",
                           code="short_pick")
        lot = lots.set_quantity(conn, lot.id, lot.quantity - line.quantity)
        movements.record(conn, lot=lot, kind="pick", quantity=-line.quantity, on=on, reference=pick_list.id)
    reservations.release_for_order(conn, pick_list.order_id, on)
    orders.set_status(conn, pick_list.order_id, "shipped")
    confirmed = pick_lists.set_status(conn, pick_list.id, "confirmed", confirmed_on=on)
    log.info("pick list %s confirmed; order %s shipped", pick_list.id, pick_list.order_id)
    return confirmed
EOF

cat > stockroom/picking/picklist.py <<'EOF'
"""Pick lists. When an order is released to the floor, its reserved lines are turned into bin-by-bin picks.

Lots are picked oldest receipt first (FIFO), so stock does not sit at the back of a bin for months.
Pick lists are printed and confirmed in the same wave, so a list only looks at what is in the bins now.
"""
from stockroom.errors import Conflict
from stockroom.logs import get_logger
from stockroom.models import PickLine
from stockroom.repos import lots, orders, pick_lists

log = get_logger("picking")


def _lots_to_pick(conn, sku, wanted):
    picks = []
    for lot in lots.for_sku(conn, sku):
        if wanted == 0:
            break
        if lot.quantity == 0:
            continue
        take = min(lot.quantity, wanted)
        picks.append(PickLine(sku, lot.id, lot.location, take))
        wanted -= take
    if wanted:
        raise Conflict(f"not enough stock in the bins to pick {sku} ({wanted} short)", code="short_pick")
    return picks


def build(conn, order_id, *, on):
    order = orders.get(conn, order_id)
    if order.status != "reserved":
        raise Conflict(f"order {order_id} is {order.status}; only reserved orders can be picked", code="not_reserved")
    picks = []
    for line in order.lines:
        picks.extend(_lots_to_pick(conn, line.sku, line.quantity))
    pick_list = pick_lists.insert(conn, order_id=order.id, created_on=on, lines=picks)
    orders.set_status(conn, order.id, "picking")
    log.info("pick list %s for %s: %d picks", pick_list.id, order.id, len(picks))
    return pick_list
EOF

: > stockroom/purchasing/__init__.py

cat > stockroom/purchasing/orders.py <<'EOF'
"""Purchase orders to suppliers, and what is still due on them."""
import datetime

from stockroom.errors import Conflict, ValidationError
from stockroom.logs import get_logger
from stockroom.money import to_decimal
from stockroom.repos import products, purchase_orders, receipts, suppliers

log = get_logger("purchasing")


def create(conn, supplier_id, lines, *, on):
    supplier = suppliers.get(conn, supplier_id)
    if not lines:
        raise ValidationError("a purchase order needs at least one line", code="no_lines", field="lines")
    rows = []
    for sku, quantity, unit_cost in lines:
        product = products.get(conn, sku)
        if product.supplier_id != supplier.id:
            raise ValidationError(f"{sku} is not bought from {supplier.name}", code="wrong_supplier", field="lines")
        if quantity <= 0:
            raise ValidationError("quantity must be positive", code="bad_quantity", field="lines")
        rows.append((sku, quantity, to_decimal(unit_cost)))
    expected = on + datetime.timedelta(days=supplier.lead_time_days)
    po = purchase_orders.insert(conn, supplier_id=supplier.id, ordered_on=on, expected_on=expected, lines=rows)
    log.info("purchase order %s raised with %s (%d lines)", po.id, supplier.name, len(rows))
    return po


def outstanding(conn, po):
    """Units still due on each line of a purchase order: {line id: units}."""
    received = receipts.units_by_sku(conn, [line.sku for line in po.lines])
    return {line.id: max(line.quantity - received.get(line.sku, 0), 0) for line in po.lines}


def received_by_line(conn, po):
    return receipts.units_by_line(conn, [line.id for line in po.lines])


def on_order_by_sku(conn):
    """Units still due from suppliers on open purchase orders: {sku: units}."""
    due = {}
    for po in purchase_orders.with_status(conn, "open"):
        left = outstanding(conn, po)
        for line in po.lines:
            due[line.sku] = due.get(line.sku, 0) + left[line.id]
    return due


def cancel(conn, po_id):
    po = purchase_orders.get(conn, po_id)
    if po.status != "open":
        raise Conflict(f"purchase order {po_id} is {po.status}", code="not_open")
    return purchase_orders.set_status(conn, po_id, "cancelled")
EOF

cat > stockroom/purchasing/receiving.py <<'EOF'
"""Receiving: every delivery becomes a new lot in the bin it is put away to."""
from stockroom.errors import Conflict, ValidationError
from stockroom.logs import get_logger
from stockroom.money import to_decimal
from stockroom.purchasing import orders as purchasing
from stockroom.quality import holds as quality
from stockroom.repos import locations, lots, movements, products, purchase_orders, receipts, suppliers

log = get_logger("receiving")


def receive_lot(conn, *, sku, location, quantity, unit_cost, on, po_line_id=None):
    """Book units into a bin as a new lot, with its receipt and ledger line. Returns the lot."""
    product = products.get(conn, sku)
    bin_ = locations.get(conn, location)
    if bin_.zone == "dock":
        raise ValidationError("put stock away to a bin, not the dock", code="bad_location", field="location")
    if quantity <= 0:
        raise ValidationError("quantity must be positive", code="bad_quantity", field="quantity")
    cost = to_decimal(unit_cost)
    if cost < 0:
        raise ValidationError("unit cost cannot be negative", code="bad_cost", field="unit_cost")
    lot = lots.insert(conn, sku=product.sku, location=bin_.code, quantity=quantity, unit_cost=cost, received_on=on)
    receipt = receipts.insert(conn, sku=product.sku, quantity=quantity, lot_id=lot.id, po_line_id=po_line_id,
                              received_on=on)
    movements.record(conn, lot=lot, kind="receipt", quantity=quantity, on=on, reference=receipt.id)
    if suppliers.get(conn, product.supplier_id).inspect_on_receipt:
        quality.place_hold(conn, lot.id, reason="inspection", note="supplier inspected on receipt", on=on)
    log.info("received %d x %s into %s as %s", quantity, product.sku, bin_.code, lot.id)
    return lot


def receive_against_po(conn, po_id, deliveries, *, on):
    """deliveries: [(sku, quantity, location)]. Books each as a lot at the line's cost; closes the PO when done."""
    po = purchase_orders.get(conn, po_id)
    if po.status != "open":
        raise Conflict(f"purchase order {po_id} is {po.status}", code="not_open")
    by_sku = {line.sku: line for line in po.lines}
    received = []
    for sku, quantity, location in deliveries:
        line = by_sku.get(sku)
        if line is None:
            raise ValidationError(f"{sku} is not on {po_id}", code="not_on_order", field="lines")
        received.append(receive_lot(conn, sku=sku, location=location, quantity=quantity, unit_cost=line.unit_cost,
                                    on=on, po_line_id=line.id))
    if not any(purchasing.outstanding(conn, po).values()):
        purchase_orders.set_status(conn, po.id, "received")
        log.info("purchase order %s fully received", po.id)
    return received
EOF

cat > stockroom/purchasing/replenishment.py <<'EOF'
"""Replenishment suggestions for the buyers, run every Monday morning.

A SKU needs buying when its net position (stock we can still sell plus what is on order) is at or below its
reorder point. The suggestion is the reorder quantity, in as many multiples as it takes to get back above it.
"""
from collections import defaultdict

from stockroom.purchasing.orders import on_order_by_sku
from stockroom.repos import lots, products, reservations, suppliers


def suggestions(conn):
    shelf = defaultdict(int)
    for lot in lots.list_all(conn):
        shelf[lot.sku] += lot.quantity
    promised = reservations.open_by_sku(conn)
    inbound = on_order_by_sku(conn)
    names = {s.id: s.name for s in suppliers.list_all(conn)}
    result = []
    for product in products.list_active(conn):
        net = shelf[product.sku] - promised.get(product.sku, 0) + inbound.get(product.sku, 0)
        if net > product.reorder_point:
            continue
        quantity = product.reorder_qty
        while net + quantity <= product.reorder_point:
            quantity += product.reorder_qty
        result.append({
            "sku": product.sku,
            "supplier_id": product.supplier_id,
            "supplier": names[product.supplier_id],
            "net_position": net,
            "reorder_point": product.reorder_point,
            "suggested_quantity": quantity,
        })
    return result
EOF

: > stockroom/quality/__init__.py

cat > stockroom/quality/holds.py <<'EOF'
"""Quality holds. QA puts a lot on hold when it is damaged, waiting for inspection, recalled or being recounted.

A held lot stays in its bin with its quantity. Only one hold can be open on a lot at a time.
"""
from stockroom.errors import Conflict, ValidationError
from stockroom.logs import get_logger
from stockroom.models import HOLD_REASONS
from stockroom.repos import holds, lots

log = get_logger("quality")


def place_hold(conn, lot_id, *, reason, note="", on):
    if reason not in HOLD_REASONS:
        raise ValidationError(f"reason must be one of {', '.join(HOLD_REASONS)}", code="bad_reason", field="reason")
    lot = lots.get(conn, lot_id)
    if holds.open_for_lot(conn, lot.id) is not None:
        raise Conflict(f"lot {lot.id} is already on hold", code="already_held")
    hold = holds.insert(conn, lot_id=lot.id, reason=reason, note=note, placed_on=on)
    log.info("hold %s placed on %s (%s, %d x %s)", hold.id, lot.id, reason, lot.quantity, lot.sku)
    return hold


def release_hold(conn, hold_id, *, on):
    hold = holds.get(conn, hold_id)
    if not hold.is_open:
        raise Conflict(f"hold {hold_id} was already released on {hold.released_on}", code="already_released")
    released = holds.release(conn, hold_id, on)
    log.info("hold %s on %s released", hold_id, hold.lot_id)
    return released


def current_hold(conn, lot_id):
    """The open hold on a lot, or None."""
    return holds.open_for_lot(conn, lot_id)


def held_lot_ids(conn):
    """Ids of every lot with an open hold."""
    return holds.open_lot_ids(conn)


def history(conn, lot_id):
    return holds.for_lot(conn, lot_id)
EOF

: > stockroom/reports/__init__.py

cat > stockroom/reports/movements.py <<'EOF'
"""The month's movement summary: units in and out per SKU and kind, for the stock controller's month-end review."""
from stockroom.dates import month_bounds
from stockroom.repos import movements


def movement_summary(conn, first):
    start, end = month_bounds(first)
    totals = {}
    for movement in movements.between(conn, start, end):
        key = (movement.sku, movement.kind)
        units, lines = totals.get(key, (0, 0))
        totals[key] = (units + movement.quantity, lines + 1)
    rows = [{"sku": sku, "kind": kind, "units": units, "lines": lines}
            for (sku, kind), (units, lines) in sorted(totals.items())]
    return {"month": first.strftime("%Y-%m"), "rows": rows}
EOF

cat > stockroom/reports/receipts.py <<'EOF'
"""The month's receiving report, which finance uses at month-end to accrue for goods not yet invoiced."""
from decimal import Decimal

from stockroom.dates import iso, month_bounds
from stockroom.money import ZERO, cents, to_decimal


def receipts_for_month(conn, first):
    start, end = month_bounds(first)
    rows = conn.execute(
        "SELECT r.id, r.sku, r.quantity, r.received_on, r.lot_id, r.po_line_id, l.unit_cost"
        " FROM receipts r JOIN lots l ON l.id = r.lot_id"
        " WHERE r.received_on >= ? AND r.received_on < ?"
        " ORDER BY r.received_on, r.id",
        (iso(start), iso(end)),
    ).fetchall()
    lines = []
    for row in rows:
        value = to_decimal(row["unit_cost"]) * Decimal(row["quantity"])
        lines.append({"receipt_id": row["id"], "date": row["received_on"], "sku": row["sku"],
                      "quantity": row["quantity"], "lot_id": row["lot_id"], "po_line_id": row["po_line_id"],
                      "value": cents(value)})
    return {
        "month": first.strftime("%Y-%m"),
        "receipts": lines,
        "units": sum(line["quantity"] for line in lines),
        "value": cents(sum((line["value"] for line in lines), ZERO)),
    }
EOF

cat > stockroom/repos/__init__.py <<'EOF'
"""Table access: rows in, frozen models out. No business rules live here."""
from stockroom.dates import from_iso


def as_date(text):
    return from_iso(text)


def as_bool(value):
    return bool(value)
EOF

cat > stockroom/repos/holds.py <<'EOF'
from stockroom.dates import iso
from stockroom.errors import NotFound
from stockroom.ids import next_id
from stockroom.models import Hold
from stockroom.repos import as_date


def _from_row(row):
    return Hold(row["id"], row["lot_id"], row["reason"], row["note"], as_date(row["placed_on"]),
                as_date(row["released_on"]))


def insert(conn, *, lot_id, reason, note, placed_on):
    hold_id = next_id(conn, "lot_holds")
    conn.execute("INSERT INTO lot_holds(id, lot_id, reason, note, placed_on) VALUES (?, ?, ?, ?, ?)",
                 (hold_id, lot_id, reason, note, iso(placed_on)))
    return get(conn, hold_id)


def get(conn, hold_id):
    row = conn.execute("SELECT * FROM lot_holds WHERE id = ?", (hold_id,)).fetchone()
    if row is None:
        raise NotFound(f"hold {hold_id} not found", field="hold_id")
    return _from_row(row)


def for_lot(conn, lot_id):
    rows = conn.execute("SELECT * FROM lot_holds WHERE lot_id = ? ORDER BY id", (lot_id,))
    return [_from_row(row) for row in rows]


def open_for_lot(conn, lot_id):
    row = conn.execute("SELECT * FROM lot_holds WHERE lot_id = ? AND released_on IS NULL", (lot_id,)).fetchone()
    return _from_row(row) if row is not None else None


def open_lot_ids(conn):
    return {row["lot_id"] for row in conn.execute("SELECT lot_id FROM lot_holds WHERE released_on IS NULL")}


def release(conn, hold_id, on):
    conn.execute("UPDATE lot_holds SET released_on = ? WHERE id = ?", (iso(on), hold_id))
    return get(conn, hold_id)
EOF

cat > stockroom/repos/locations.py <<'EOF'
from stockroom.errors import NotFound
from stockroom.models import Location


def insert(conn, location):
    conn.execute("INSERT INTO locations(code, zone) VALUES (?, ?)", (location.code, location.zone))
    return location


def get(conn, code):
    row = conn.execute("SELECT * FROM locations WHERE code = ?", (code,)).fetchone()
    if row is None:
        raise NotFound(f"location {code} not found", field="location")
    return Location(row["code"], row["zone"])


def list_all(conn):
    return [Location(row["code"], row["zone"]) for row in conn.execute("SELECT * FROM locations ORDER BY code")]


def in_zone(conn, zone):
    rows = conn.execute("SELECT * FROM locations WHERE zone = ? ORDER BY code", (zone,))
    return [Location(row["code"], row["zone"]) for row in rows]
EOF

cat > stockroom/repos/lots.py <<'EOF'
from stockroom.dates import iso
from stockroom.errors import NotFound
from stockroom.ids import next_id
from stockroom.models import Lot
from stockroom.money import format_amount, to_decimal
from stockroom.repos import as_date


def _from_row(row):
    return Lot(row["id"], row["sku"], row["location"], row["quantity"], to_decimal(row["unit_cost"]),
               as_date(row["received_on"]))


def insert(conn, *, sku, location, quantity, unit_cost, received_on):
    lot_id = next_id(conn, "lots")
    conn.execute(
        "INSERT INTO lots(id, sku, location, quantity, unit_cost, received_on) VALUES (?, ?, ?, ?, ?, ?)",
        (lot_id, sku, location, quantity, format_amount(unit_cost), iso(received_on)),
    )
    return get(conn, lot_id)


def get(conn, lot_id):
    row = conn.execute("SELECT * FROM lots WHERE id = ?", (lot_id,)).fetchone()
    if row is None:
        raise NotFound(f"lot {lot_id} not found", field="lot_id")
    return _from_row(row)


def for_sku(conn, sku):
    """Every lot of a SKU, oldest receipt first."""
    rows = conn.execute("SELECT * FROM lots WHERE sku = ? ORDER BY received_on, id", (sku,))
    return [_from_row(row) for row in rows]


def at_location(conn, code):
    rows = conn.execute("SELECT * FROM lots WHERE location = ? ORDER BY sku, received_on, id", (code,))
    return [_from_row(row) for row in rows]


def list_all(conn):
    return [_from_row(row) for row in conn.execute("SELECT * FROM lots ORDER BY id")]


def set_quantity(conn, lot_id, quantity):
    conn.execute("UPDATE lots SET quantity = ? WHERE id = ?", (quantity, lot_id))
    return get(conn, lot_id)


def set_location(conn, lot_id, code):
    conn.execute("UPDATE lots SET location = ? WHERE id = ?", (code, lot_id))
    return get(conn, lot_id)
EOF

cat > stockroom/repos/movements.py <<'EOF'
from stockroom.dates import iso
from stockroom.ids import next_id
from stockroom.models import Movement
from stockroom.repos import as_date

KINDS = ("receipt", "pick", "move_out", "move_in", "count")


def _from_row(row):
    return Movement(row["id"], row["lot_id"], row["sku"], row["kind"], row["quantity"], as_date(row["moved_on"]),
                    row["reference"])


def record(conn, *, lot, kind, quantity, on, reference=None):
    """Write one ledger line. Quantity is signed: positive into the lot, negative out of it."""
    if kind not in KINDS:
        raise ValueError(f"unknown movement kind {kind!r}")
    movement_id = next_id(conn, "movements")
    conn.execute(
        "INSERT INTO movements(id, lot_id, sku, kind, quantity, moved_on, reference) VALUES (?, ?, ?, ?, ?, ?, ?)",
        (movement_id, lot.id, lot.sku, kind, quantity, iso(on), reference),
    )
    return Movement(movement_id, lot.id, lot.sku, kind, quantity, on, reference)


def for_lot(conn, lot_id):
    rows = conn.execute("SELECT * FROM movements WHERE lot_id = ? ORDER BY id", (lot_id,))
    return [_from_row(row) for row in rows]


def between(conn, start, end):
    rows = conn.execute("SELECT * FROM movements WHERE moved_on BETWEEN ? AND ? ORDER BY moved_on, id",
                        (iso(start), iso(end)))
    return [_from_row(row) for row in rows]
EOF

cat > stockroom/repos/orders.py <<'EOF'
from stockroom.dates import iso
from stockroom.errors import NotFound
from stockroom.ids import next_id
from stockroom.models import Order, OrderLine
from stockroom.repos import as_date


def _lines(conn, order_id):
    rows = conn.execute("SELECT sku, quantity FROM order_lines WHERE order_id = ? ORDER BY line_no", (order_id,))
    return tuple(OrderLine(row["sku"], row["quantity"]) for row in rows)


def _from_row(conn, row):
    return Order(row["id"], row["reference"], row["status"], as_date(row["placed_on"]), _lines(conn, row["id"]))


def insert(conn, *, reference, status, placed_on, lines):
    order_id = next_id(conn, "orders")
    conn.execute("INSERT INTO orders(id, reference, status, placed_on) VALUES (?, ?, ?, ?)",
                 (order_id, reference, status, iso(placed_on)))
    for number, line in enumerate(lines, start=1):
        conn.execute("INSERT INTO order_lines(order_id, line_no, sku, quantity) VALUES (?, ?, ?, ?)",
                     (order_id, number, line.sku, line.quantity))
    return get(conn, order_id)


def get(conn, order_id):
    row = conn.execute("SELECT * FROM orders WHERE id = ?", (order_id,)).fetchone()
    if row is None:
        raise NotFound(f"order {order_id} not found", field="order_id")
    return _from_row(conn, row)


def by_reference(conn, reference):
    row = conn.execute("SELECT * FROM orders WHERE reference = ?", (reference,)).fetchone()
    return _from_row(conn, row) if row is not None else None


def with_status(conn, status):
    rows = conn.execute("SELECT * FROM orders WHERE status = ? ORDER BY placed_on, id", (status,))
    return [_from_row(conn, row) for row in rows]


def set_status(conn, order_id, status):
    conn.execute("UPDATE orders SET status = ? WHERE id = ?", (status, order_id))
    return get(conn, order_id)
EOF

cat > stockroom/repos/pick_lists.py <<'EOF'
from stockroom.dates import iso
from stockroom.errors import NotFound
from stockroom.ids import next_id
from stockroom.models import PickLine, PickList
from stockroom.repos import as_date


def _lines(conn, pick_list_id):
    rows = conn.execute("SELECT * FROM pick_lines WHERE pick_list_id = ? ORDER BY line_no", (pick_list_id,))
    return tuple(PickLine(row["sku"], row["lot_id"], row["location"], row["quantity"]) for row in rows)


def _from_row(conn, row):
    return PickList(row["id"], row["order_id"], row["status"], as_date(row["created_on"]),
                    as_date(row["confirmed_on"]), _lines(conn, row["id"]))


def insert(conn, *, order_id, created_on, lines):
    pick_list_id = next_id(conn, "pick_lists")
    conn.execute("INSERT INTO pick_lists(id, order_id, status, created_on) VALUES (?, ?, 'open', ?)",
                 (pick_list_id, order_id, iso(created_on)))
    for number, line in enumerate(lines, start=1):
        conn.execute(
            "INSERT INTO pick_lines(pick_list_id, line_no, sku, lot_id, location, quantity) VALUES (?, ?, ?, ?, ?, ?)",
            (pick_list_id, number, line.sku, line.lot_id, line.location, line.quantity),
        )
    return get(conn, pick_list_id)


def get(conn, pick_list_id):
    row = conn.execute("SELECT * FROM pick_lists WHERE id = ?", (pick_list_id,)).fetchone()
    if row is None:
        raise NotFound(f"pick list {pick_list_id} not found", field="pick_list_id")
    return _from_row(conn, row)


def for_order(conn, order_id):
    rows = conn.execute("SELECT * FROM pick_lists WHERE order_id = ? ORDER BY id", (order_id,))
    return [_from_row(conn, row) for row in rows]


def set_status(conn, pick_list_id, status, confirmed_on=None):
    conn.execute("UPDATE pick_lists SET status = ?, confirmed_on = ? WHERE id = ?",
                 (status, iso(confirmed_on), pick_list_id))
    return get(conn, pick_list_id)
EOF

cat > stockroom/repos/products.py <<'EOF'
from stockroom.errors import NotFound
from stockroom.models import Product
from stockroom.repos import as_bool


def _from_row(row):
    return Product(row["sku"], row["name"], row["supplier_id"], row["reorder_point"], row["reorder_qty"],
                   row["low_stock_level"], as_bool(row["active"]))


def insert(conn, product):
    conn.execute(
        "INSERT INTO products(sku, name, supplier_id, reorder_point, reorder_qty, low_stock_level, active)"
        " VALUES (?, ?, ?, ?, ?, ?, ?)",
        (product.sku, product.name, product.supplier_id, product.reorder_point, product.reorder_qty,
         product.low_stock_level, int(product.active)),
    )
    return product


def get(conn, sku):
    row = conn.execute("SELECT * FROM products WHERE sku = ?", (sku,)).fetchone()
    if row is None:
        raise NotFound(f"product {sku} not found", field="sku")
    return _from_row(row)


def exists(conn, sku):
    return conn.execute("SELECT 1 FROM products WHERE sku = ?", (sku,)).fetchone() is not None


def list_all(conn):
    return [_from_row(row) for row in conn.execute("SELECT * FROM products ORDER BY sku")]


def list_active(conn):
    return [_from_row(row) for row in conn.execute("SELECT * FROM products WHERE active = 1 ORDER BY sku")]


def set_active(conn, sku, active):
    conn.execute("UPDATE products SET active = ? WHERE sku = ?", (int(active), sku))
    return get(conn, sku)
EOF

cat > stockroom/repos/purchase_orders.py <<'EOF'
from stockroom.dates import iso
from stockroom.errors import NotFound
from stockroom.ids import next_id
from stockroom.models import PurchaseOrder, PurchaseOrderLine
from stockroom.money import format_amount, to_decimal
from stockroom.repos import as_date


def _lines(conn, po_id):
    rows = conn.execute("SELECT * FROM po_lines WHERE po_id = ? ORDER BY id", (po_id,))
    return tuple(PurchaseOrderLine(row["id"], row["sku"], row["quantity"], to_decimal(row["unit_cost"]))
                 for row in rows)


def _from_row(conn, row):
    return PurchaseOrder(row["id"], row["supplier_id"], row["status"], as_date(row["ordered_on"]),
                         as_date(row["expected_on"]), _lines(conn, row["id"]))


def insert(conn, *, supplier_id, ordered_on, expected_on, lines):
    po_id = next_id(conn, "purchase_orders")
    conn.execute("INSERT INTO purchase_orders(id, supplier_id, status, ordered_on, expected_on)"
                 " VALUES (?, ?, 'open', ?, ?)", (po_id, supplier_id, iso(ordered_on), iso(expected_on)))
    for sku, quantity, unit_cost in lines:
        conn.execute("INSERT INTO po_lines(id, po_id, sku, quantity, unit_cost) VALUES (?, ?, ?, ?, ?)",
                     (next_id(conn, "po_lines"), po_id, sku, quantity, format_amount(unit_cost)))
    return get(conn, po_id)


def get(conn, po_id):
    row = conn.execute("SELECT * FROM purchase_orders WHERE id = ?", (po_id,)).fetchone()
    if row is None:
        raise NotFound(f"purchase order {po_id} not found", field="po_id")
    return _from_row(conn, row)


def with_status(conn, status):
    rows = conn.execute("SELECT * FROM purchase_orders WHERE status = ? ORDER BY id", (status,))
    return [_from_row(conn, row) for row in rows]


def list_all(conn):
    return [_from_row(conn, row) for row in conn.execute("SELECT * FROM purchase_orders ORDER BY id")]


def set_status(conn, po_id, status):
    conn.execute("UPDATE purchase_orders SET status = ? WHERE id = ?", (status, po_id))
    return get(conn, po_id)
EOF

cat > stockroom/repos/receipts.py <<'EOF'
from stockroom.dates import iso
from stockroom.ids import next_id
from stockroom.models import Receipt
from stockroom.repos import as_date


def _from_row(row):
    return Receipt(row["id"], row["sku"], row["quantity"], row["lot_id"], row["po_line_id"],
                   as_date(row["received_on"]))


def insert(conn, *, sku, quantity, lot_id, po_line_id, received_on):
    receipt_id = next_id(conn, "receipts")
    conn.execute("INSERT INTO receipts(id, po_line_id, sku, quantity, lot_id, received_on) VALUES (?, ?, ?, ?, ?, ?)",
                 (receipt_id, po_line_id, sku, quantity, lot_id, iso(received_on)))
    return Receipt(receipt_id, sku, quantity, lot_id, po_line_id, received_on)


def for_lot(conn, lot_id):
    row = conn.execute("SELECT * FROM receipts WHERE lot_id = ?", (lot_id,)).fetchone()
    return _from_row(row) if row is not None else None


def units_by_sku(conn, skus):
    """Units received so far for each of the given SKUs: {sku: units}."""
    if not skus:
        return {}
    marks = ", ".join("?" for _ in skus)
    rows = conn.execute(f"SELECT sku, SUM(quantity) AS units FROM receipts WHERE sku IN ({marks}) GROUP BY sku",
                        tuple(skus))
    return {row["sku"]: row["units"] for row in rows}


def units_by_line(conn, line_ids):
    """Units received so far against each of the given purchase-order lines: {line id: units}."""
    if not line_ids:
        return {}
    marks = ", ".join("?" for _ in line_ids)
    rows = conn.execute(f"SELECT po_line_id, SUM(quantity) AS units FROM receipts WHERE po_line_id IN ({marks})"
                        " GROUP BY po_line_id", tuple(line_ids))
    return {row["po_line_id"]: row["units"] for row in rows}
EOF

cat > stockroom/repos/reservations.py <<'EOF'
from stockroom.dates import iso
from stockroom.ids import next_id
from stockroom.models import Reservation
from stockroom.repos import as_date


def _from_row(row):
    return Reservation(row["id"], row["order_id"], row["sku"], row["quantity"], as_date(row["created_on"]),
                       as_date(row["released_on"]))


def insert(conn, *, order_id, sku, quantity, created_on):
    reservation_id = next_id(conn, "reservations")
    conn.execute("INSERT INTO reservations(id, order_id, sku, quantity, created_on) VALUES (?, ?, ?, ?, ?)",
                 (reservation_id, order_id, sku, quantity, iso(created_on)))
    return Reservation(reservation_id, order_id, sku, quantity, created_on, None)


def for_order(conn, order_id):
    rows = conn.execute("SELECT * FROM reservations WHERE order_id = ? ORDER BY id", (order_id,))
    return [_from_row(row) for row in rows]


def open_quantity(conn, sku):
    """Units of a SKU promised to orders that have not shipped or been cancelled."""
    row = conn.execute("SELECT COALESCE(SUM(quantity), 0) FROM reservations WHERE sku = ? AND released_on IS NULL",
                       (sku,)).fetchone()
    return row[0]


def open_by_sku(conn):
    rows = conn.execute("SELECT sku, SUM(quantity) AS units FROM reservations WHERE released_on IS NULL GROUP BY sku")
    return {row["sku"]: row["units"] for row in rows}


def release_for_order(conn, order_id, on):
    conn.execute("UPDATE reservations SET released_on = ? WHERE order_id = ? AND released_on IS NULL",
                 (iso(on), order_id))
EOF

cat > stockroom/repos/suppliers.py <<'EOF'
from stockroom.errors import NotFound
from stockroom.models import Supplier
from stockroom.repos import as_bool


def _from_row(row):
    return Supplier(row["id"], row["name"], row["lead_time_days"], as_bool(row["inspect_on_receipt"]))


def insert(conn, supplier):
    conn.execute("INSERT INTO suppliers(id, name, lead_time_days, inspect_on_receipt) VALUES (?, ?, ?, ?)",
                 (supplier.id, supplier.name, supplier.lead_time_days, int(supplier.inspect_on_receipt)))
    return supplier


def get(conn, supplier_id):
    row = conn.execute("SELECT * FROM suppliers WHERE id = ?", (supplier_id,)).fetchone()
    if row is None:
        raise NotFound(f"supplier {supplier_id} not found", field="supplier_id")
    return _from_row(row)


def list_all(conn):
    return [_from_row(row) for row in conn.execute("SELECT * FROM suppliers ORDER BY id")]
EOF

cat > stockroom/seed.py <<'EOF'
"""Demo data: suppliers, the catalogue and the bins. Used by `python3 -m stockroom seed` and the tests."""
from stockroom import db
from stockroom.models import Location, Product, Supplier
from stockroom.repos import locations, products, suppliers

SUPPLIERS = (
    Supplier("sup_01", "Kiln & Co", 14, False),
    Supplier("sup_02", "Northbrook Metals", 21, True),
    Supplier("sup_03", "Loft Home Supply", 10, False),
)

PRODUCTS = (
    Product("BOWL-STONE", "Stoneware bowl", "sup_01", 30, 72, 10, True),
    Product("CANDLE-SOY", "Soy candle, cedar", "sup_01", 50, 120, 15, True),
    Product("KETTLE-STEEL", "Stovetop kettle, steel", "sup_02", 10, 24, 5, True),
    Product("LAMP-RATTAN", "Rattan pendant lamp", "sup_03", 15, 60, 4, True),
    Product("MUG-STONE", "Stoneware mug", "sup_01", 40, 96, 12, True),
    Product("PAN-CAST", "Cast iron pan, 26 cm", "sup_02", 8, 24, 3, True),
    Product("TEA-ROOIBOS", "Rooibos tea, 250 g", "sup_03", 30, 80, 10, True),
    Product("THROW-WOOL", "Wool throw", "sup_03", 12, 36, 4, True),
    Product("VASE-GLASS", "Glass bud vase", "sup_01", 10, 24, 3, False),
)

LOCATIONS = (
    Location("A-01-01", "pick"), Location("A-01-02", "pick"), Location("A-02-01", "pick"),
    Location("A-02-02", "pick"), Location("A-03-01", "pick"), Location("A-03-02", "pick"),
    Location("B-01-01", "bulk"), Location("B-01-02", "bulk"), Location("B-02-01", "bulk"),
    Location("RET-01", "returns"), Location("DOCK-01", "dock"),
)


def seed(service):
    """Load the demo data into an empty database. Returns the products."""
    with db.transaction(service.conn):
        for supplier in SUPPLIERS:
            suppliers.insert(service.conn, supplier)
        for product in PRODUCTS:
            products.insert(service.conn, product)
        for location in LOCATIONS:
            locations.insert(service.conn, location)
    return list(PRODUCTS)
EOF

cat > stockroom/service.py <<'EOF'
"""The service facade: one database connection, a clock and settings. The API and the CLI both go through it."""
from dataclasses import dataclass, field

from stockroom import db
from stockroom.alerts import low_stock
from stockroom.clock import SystemClock
from stockroom.config import Settings
from stockroom.counting import counts, sheets
from stockroom.errors import ValidationError
from stockroom.finance.valuation import valuation
from stockroom.integrations import erp
from stockroom.inventory import levels, moves, putaway
from stockroom.logs import get_logger
from stockroom.migrations import migrate
from stockroom.models import Product
from stockroom.orders import allocation, lifecycle
from stockroom.picking import confirm, picklist
from stockroom.purchasing import orders as purchasing
from stockroom.purchasing import receiving, replenishment
from stockroom.quality import holds
from stockroom.reports.movements import movement_summary
from stockroom.reports.receipts import receipts_for_month
from stockroom.repos import products, suppliers
from stockroom.storefront.feed import build_feed

log = get_logger("service")


@dataclass
class Service:
    conn: object
    clock: object = field(default_factory=SystemClock)
    settings: Settings = field(default_factory=Settings.from_env)

    def today(self):
        return self.clock.today()

    # catalogue

    def add_product(self, *, sku, name, supplier_id, reorder_point, reorder_qty, low_stock_level):
        suppliers.get(self.conn, supplier_id)
        if not sku or sku != sku.upper() or " " in sku:
            raise ValidationError("a SKU is upper case with no spaces", code="bad_sku", field="sku")
        if min(reorder_point, reorder_qty, low_stock_level) < 0 or reorder_qty == 0:
            raise ValidationError("reorder settings must be positive", code="bad_reorder", field="reorder_qty")
        with db.transaction(self.conn):
            return products.insert(self.conn, Product(sku, name, supplier_id, reorder_point, reorder_qty,
                                                      low_stock_level, True))

    def deactivate_product(self, sku):
        """Stop selling a product. Its stock stays where it is until it is sold off or written off."""
        with db.transaction(self.conn):
            products.get(self.conn, sku)
            return products.set_active(self.conn, sku, False)

    def stock_position(self, sku):
        return levels.stock_position(self.conn, sku)

    def storefront_feed(self):
        return build_feed(self.conn, self.today())

    # stock in and around the building

    def receive(self, *, sku, location, quantity, unit_cost):
        """An unplanned receipt: stock that arrives without a purchase order (samples, found stock)."""
        with db.transaction(self.conn):
            return receiving.receive_lot(self.conn, sku=sku, location=location, quantity=quantity,
                                         unit_cost=unit_cost, on=self.today())

    def suggest_bin(self, sku, quantity):
        return putaway.suggest(self.conn, sku, quantity)

    def move_lot(self, lot_id, *, to, quantity):
        with db.transaction(self.conn):
            return moves.move(self.conn, lot_id, to=to, quantity=quantity, on=self.today())

    def place_hold(self, lot_id, *, reason, note=""):
        with db.transaction(self.conn):
            return holds.place_hold(self.conn, lot_id, reason=reason, note=note, on=self.today())

    def release_hold(self, hold_id):
        with db.transaction(self.conn):
            return holds.release_hold(self.conn, hold_id, on=self.today())

    def record_count(self, lot_id, counted, *, counter):
        with db.transaction(self.conn):
            return counts.record_count(self.conn, lot_id, counted, on=self.today(), counter=counter)

    def count_sheet(self, location):
        return sheets.count_sheet(self.conn, location)

    # customer orders

    def place_order(self, reference, lines):
        with db.transaction(self.conn):
            return allocation.place_order(self.conn, reference, lines, on=self.today())

    def allocate(self, order_id):
        with db.transaction(self.conn):
            return allocation.allocate(self.conn, order_id, on=self.today())

    def cancel_order(self, order_id):
        with db.transaction(self.conn):
            return lifecycle.cancel(self.conn, order_id, on=self.today())

    def build_pick_list(self, order_id):
        with db.transaction(self.conn):
            return picklist.build(self.conn, order_id, on=self.today())

    def confirm_pick_list(self, pick_list_id):
        with db.transaction(self.conn):
            return confirm.confirm(self.conn, pick_list_id, on=self.today())

    # purchasing

    def create_purchase_order(self, supplier_id, lines):
        with db.transaction(self.conn):
            return purchasing.create(self.conn, supplier_id, lines, on=self.today())

    def receive_purchase_order(self, po_id, deliveries):
        with db.transaction(self.conn):
            return receiving.receive_against_po(self.conn, po_id, deliveries, on=self.today())

    def cancel_purchase_order(self, po_id):
        with db.transaction(self.conn):
            return purchasing.cancel(self.conn, po_id)

    def replenishment(self):
        return replenishment.suggestions(self.conn)

    # scheduled jobs and reports

    def run_low_stock_alerts(self):
        with db.transaction(self.conn):
            return low_stock.run(self.conn, on=self.today(), recipient=self.settings.alert_recipient)

    def valuation(self):
        return valuation(self.conn)

    def receipts_report(self, first_of_month):
        return receipts_for_month(self.conn, first_of_month)

    def movement_summary(self, first_of_month):
        return movement_summary(self.conn, first_of_month)

    def erp_records(self):
        return erp.nightly_records(self.conn, self.today(), self.settings.warehouse_code)


def open_service(path=":memory:", *, clock=None, settings=None):
    conn = db.connect(path)
    migrate(conn)
    service = Service(conn)
    if clock is not None:
        service.clock = clock
    if settings is not None:
        service.settings = settings
    return service
EOF

: > stockroom/storefront/__init__.py

cat > stockroom/storefront/feed.py <<'EOF'
"""The storefront feed. The shop polls it every five minutes and shows "In stock" and the quantity from it.

Inactive products are left out; the shop hides them.
"""
from stockroom.dates import iso

FEED_SQL = """
    SELECT p.sku, p.name,
           COALESCE((SELECT SUM(l.quantity) FROM lots l WHERE l.sku = p.sku), 0) AS stock,
           COALESCE((SELECT SUM(r.quantity) FROM reservations r
                     WHERE r.sku = p.sku AND r.released_on IS NULL), 0) AS promised
    FROM products p
    WHERE p.active = 1
    ORDER BY p.sku
"""


def build_feed(conn, today):
    items = []
    for row in conn.execute(FEED_SQL):
        quantity = max(row["stock"] - row["promised"], 0)
        items.append({"sku": row["sku"], "title": row["name"], "quantity": quantity, "in_stock": quantity > 0})
    return {"generated_on": iso(today), "items": items}
EOF

cat > tests/__init__.py <<'EOF'
"""Test package setup: service logs go to stderr so a failing test shows what the service did."""
import logging
import os
import sys

logging.basicConfig(
    stream=sys.stderr,
    level=os.environ.get("STOCKROOM_TEST_LOG_LEVEL", "INFO"),
    format="%(levelname)-5s %(name)s: %(message)s",
)
EOF

cat > tests/helpers.py <<'EOF'
"""Shared fixtures: a seeded in-memory service with a pinned date."""
import datetime

from stockroom.api.app import handle
from stockroom.clock import FixedClock
from stockroom.config import Settings
from stockroom.seed import seed
from stockroom.service import open_service

DAY = datetime.date(2026, 11, 2)


def make_service(day=DAY, environ=None):
    return open_service(":memory:", clock=FixedClock(day), settings=Settings.from_env(environ or {}))


def seeded(day=DAY, environ=None):
    """A service with the demo suppliers, catalogue and bins."""
    service = make_service(day, environ)
    seed(service)
    return service


def stock(service, sku, quantity, location="A-01-01", cost="2.00"):
    """Book an unplanned receipt and return the lot."""
    return service.receive(sku=sku, location=location, quantity=quantity, unit_cost=cost)


def api(service, method, path, body=None, query=None):
    return handle(service, method, path, body, query)


def d(text):
    return datetime.date.fromisoformat(text)
EOF

cat > tests/test_api_catalog.py <<'EOF'
import unittest

from tests.helpers import api, seeded, stock

PRODUCT_FIELDS = ["active", "low_stock_level", "name", "reorder_point", "reorder_qty", "sku", "supplier_id"]


class ProductApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_list_shows_active_products_in_sku_order(self):
        status, body = api(self.service, "GET", "/products")
        self.assertEqual(status, 200)
        skus = [p["sku"] for p in body["products"]]
        self.assertEqual(skus, sorted(skus))
        self.assertNotIn("VASE-GLASS", skus)

    def test_list_all_includes_inactive(self):
        _, body = api(self.service, "GET", "/products", query={"all": "true"})
        self.assertIn("VASE-GLASS", [p["sku"] for p in body["products"]])

    def test_product_fields(self):
        _, body = api(self.service, "GET", "/products/MUG-STONE")
        self.assertEqual(sorted(body), PRODUCT_FIELDS)
        self.assertIs(body["active"], True)
        self.assertEqual(body["reorder_point"], 40)

    def test_unknown_product_is_404(self):
        status, body = api(self.service, "GET", "/products/NOPE")
        self.assertEqual(status, 404)
        self.assertEqual(body["error"]["field"], "sku")

    def test_create_product(self):
        status, body = api(self.service, "POST", "/products", {
            "sku": "JUG-STONE", "name": "Stoneware jug", "supplier_id": "sup_01",
            "reorder_point": 6, "reorder_qty": 12, "low_stock_level": 2})
        self.assertEqual(status, 201)
        self.assertEqual(body["sku"], "JUG-STONE")
        self.assertIs(body["active"], True)

    def test_create_rejects_lower_case_sku(self):
        status, body = api(self.service, "POST", "/products", {
            "sku": "jug", "name": "Jug", "supplier_id": "sup_01", "reorder_point": 6, "reorder_qty": 12})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"]["code"], "bad_sku")

    def test_create_rejects_unknown_supplier(self):
        status, _ = api(self.service, "POST", "/products", {
            "sku": "JUG", "name": "Jug", "supplier_id": "sup_99", "reorder_point": 6, "reorder_qty": 12})
        self.assertEqual(status, 404)

    def test_create_rejects_zero_reorder_quantity(self):
        status, body = api(self.service, "POST", "/products", {
            "sku": "JUG", "name": "Jug", "supplier_id": "sup_01", "reorder_point": 6, "reorder_qty": 0})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"]["field"], "reorder_qty")

    def test_create_requires_name(self):
        status, body = api(self.service, "POST", "/products", {"sku": "JUG", "supplier_id": "sup_01"})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"]["field"], "name")

    def test_deactivate_hides_product(self):
        status, body = api(self.service, "POST", "/products/THROW-WOOL/deactivate")
        self.assertEqual(status, 200)
        self.assertIs(body["active"], False)
        _, listed = api(self.service, "GET", "/products")
        self.assertNotIn("THROW-WOOL", [p["sku"] for p in listed["products"]])


class StockEndpointTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_fields(self):
        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
        self.assertEqual(sorted(body), ["available", "on_hand", "reserved", "sku"])

    def test_empty_product(self):
        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
        self.assertEqual((body["on_hand"], body["reserved"], body["available"]), (0, 0, 0))

    def test_counts_every_lot(self):
        stock(self.service, "MUG-STONE", 30)
        stock(self.service, "MUG-STONE", 12, location="B-01-01")
        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
        self.assertEqual((body["on_hand"], body["available"]), (42, 42))

    def test_reservations_reduce_available(self):
        stock(self.service, "MUG-STONE", 30)
        self.service.place_order("W-1001", [("MUG-STONE", 4)])
        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
        self.assertEqual((body["on_hand"], body["reserved"], body["available"]), (30, 4, 26))

    def test_shipped_orders_leave_on_hand(self):
        stock(self.service, "MUG-STONE", 30)
        order = self.service.place_order("W-1001", [("MUG-STONE", 4)])
        self.service.confirm_pick_list(self.service.build_pick_list(order.id).id)
        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
        self.assertEqual((body["on_hand"], body["reserved"], body["available"]), (26, 0, 26))

    def test_unknown_sku_is_404(self):
        status, _ = api(self.service, "GET", "/products/NOPE/stock")
        self.assertEqual(status, 404)


class RoutingTest(unittest.TestCase):
    def test_unknown_path_is_404(self):
        status, body = api(seeded(), "GET", "/nowhere")
        self.assertEqual(status, 404)
        self.assertEqual(body["error"]["code"], "no_route")

    def test_wrong_method_is_405(self):
        status, _ = api(seeded(), "DELETE", "/products")
        self.assertEqual(status, 405)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_lots.py <<'EOF'
import unittest

from tests.helpers import api, seeded

LOT_FIELDS = ["hold", "id", "location", "quantity", "received_on", "sku", "unit_cost"]


def receive(service, **overrides):
    body = {"sku": "MUG-STONE", "quantity": 24, "location": "A-01-02", "unit_cost": "2.35"}
    body.update(overrides)
    return api(service, "POST", "/lots", body)


class ReceiveLotTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_creates_lot(self):
        status, body = receive(self.service)
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), LOT_FIELDS)
        self.assertEqual(body, {"id": "lot_0001", "sku": "MUG-STONE", "location": "A-01-02", "quantity": 24,
                                "unit_cost": "2.35", "received_on": "2026-11-02", "hold": None})

    def test_ids_run_on(self):
        receive(self.service)
        _, body = receive(self.service, location="B-01-01")
        self.assertEqual(body["id"], "lot_0002")

    def test_get_lot(self):
        receive(self.service)
        status, body = api(self.service, "GET", "/lots/lot_0001")
        self.assertEqual(status, 200)
        self.assertEqual(body["quantity"], 24)

    def test_unknown_lot_is_404(self):
        status, _ = api(self.service, "GET", "/lots/lot_0099")
        self.assertEqual(status, 404)

    def test_receipt_is_in_the_ledger(self):
        receive(self.service)
        _, body = api(self.service, "GET", "/lots/lot_0001/movements")
        self.assertEqual([(m["kind"], m["quantity"], m["reference"]) for m in body["movements"]],
                         [("receipt", 24, "rcp_0001")])

    def test_quantity_must_be_whole_and_positive(self):
        for bad in (0, -3, "4", 2.5, True):
            with self.subTest(quantity=bad):
                status, body = receive(self.service, quantity=bad)
                self.assertEqual(status, 400)
                self.assertEqual(body["error"]["field"], "quantity")

    def test_cost_must_be_a_decimal_string(self):
        for bad in (2.35, "abc", "2.355"):
            with self.subTest(unit_cost=bad):
                status, body = receive(self.service, unit_cost=bad)
                self.assertEqual(status, 400)
                self.assertEqual(body["error"]["field"], "unit_cost")

    def test_negative_cost_rejected(self):
        status, body = receive(self.service, unit_cost="-1.00")
        self.assertEqual((status, body["error"]["code"]), (400, "bad_cost"))

    def test_dock_is_not_a_bin(self):
        status, body = receive(self.service, location="DOCK-01")
        self.assertEqual((status, body["error"]["code"]), (400, "bad_location"))

    def test_unknown_location_is_404(self):
        status, body = receive(self.service, location="Z-99")
        self.assertEqual((status, body["error"]["field"]), (404, "location"))

    def test_unknown_sku_is_404(self):
        status, _ = receive(self.service, sku="NOPE")
        self.assertEqual(status, 404)

    def test_missing_fields(self):
        status, body = api(self.service, "POST", "/lots", {"sku": "MUG-STONE"})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"]["code"], "missing_field")


class CountTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        receive(self.service)

    def test_count_with_difference_adjusts_the_lot(self):
        status, body = api(self.service, "POST", "/lots/lot_0001/counts", {"counter": "thandi", "counted": 22})
        self.assertEqual(status, 200)
        self.assertEqual(body, {"lot_id": "lot_0001", "expected": 24, "counted": 22, "adjusted_by": -2})
        self.assertEqual(api(self.service, "GET", "/lots/lot_0001")[1]["quantity"], 22)

    def test_count_found_more(self):
        _, body = api(self.service, "POST", "/lots/lot_0001/counts", {"counter": "thandi", "counted": 25})
        self.assertEqual(body["adjusted_by"], 1)

    def test_matching_count_writes_nothing(self):
        api(self.service, "POST", "/lots/lot_0001/counts", {"counter": "thandi", "counted": 24})
        _, body = api(self.service, "GET", "/lots/lot_0001/movements")
        self.assertEqual([m["kind"] for m in body["movements"]], ["receipt"])

    def test_count_line_in_ledger(self):
        api(self.service, "POST", "/lots/lot_0001/counts", {"counter": "thandi", "counted": 20})
        _, body = api(self.service, "GET", "/lots/lot_0001/movements")
        self.assertEqual(body["movements"][-1]["kind"], "count")
        self.assertEqual(body["movements"][-1]["quantity"], -4)
        self.assertEqual(body["movements"][-1]["reference"], "count by thandi")

    def test_negative_count_rejected(self):
        status, _ = api(self.service, "POST", "/lots/lot_0001/counts", {"counter": "thandi", "counted": -1})
        self.assertEqual(status, 400)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_cli.py <<'EOF'
import json
import os
import subprocess
import sys
import tempfile
import unittest


class CliTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.folder.name, "stockroom.db")
        self.cli("init")
        self.cli("seed")

    def tearDown(self):
        self.folder.cleanup()

    def cli(self, *args, expect=0):
        env = dict(os.environ, STOCKROOM_LOG_LEVEL="WARNING")
        done = subprocess.run([sys.executable, "-m", "stockroom", "--db", self.db, "--on", "2026-11-02", *args],
                              capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(done.returncode, expect, (args, done.stdout[-300:], done.stderr[-300:]))
        return done.stdout

    def test_init_twice_is_harmless(self):
        self.assertIn("database ready", self.cli("init"))

    def test_receive_and_show(self):
        lot = json.loads(self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24",
                                  "--cost", "2.10"))
        self.assertEqual((lot["id"], lot["quantity"], lot["unit_cost"]), ("lot_0001", 24, "2.10"))
        self.assertEqual(json.loads(self.cli("lot", "lot_0001"))["location"], "A-01-01")

    def test_stock(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        self.assertEqual(json.loads(self.cli("stock", "MUG-STONE")),
                         {"sku": "MUG-STONE", "on_hand": 24, "reserved": 0, "available": 24})

    def test_order_pick_and_confirm(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        order = json.loads(self.cli("order", "--reference", "W-1", "--line", "MUG-STONE:4"))
        self.assertEqual(order["status"], "reserved")
        pick_list = json.loads(self.cli("pick-list", order["id"]))
        self.assertEqual(json.loads(self.cli("confirm", pick_list["id"]))["status"], "confirmed")
        self.assertEqual(json.loads(self.cli("stock", "MUG-STONE"))["on_hand"], 20)

    def test_purchase_order_and_delivery(self):
        po = json.loads(self.cli("po", "--supplier", "sup_01", "--line", "MUG-STONE:96:2.10"))
        lots = json.loads(self.cli("receive-po", po["id"], "--line", "MUG-STONE:96:B-01-01"))
        self.assertEqual([(l["sku"], l["quantity"], l["unit_cost"]) for l in lots], [("MUG-STONE", 96, "2.10")])

    def test_hold_and_release(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        hold = json.loads(self.cli("hold", "lot_0001", "--reason", "damaged", "--note", "crushed box"))
        self.assertEqual(hold["reason"], "damaged")
        self.assertIsNotNone(json.loads(self.cli("release", hold["id"]))["released_on"])

    def test_feed_and_valuation(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        feed = {i["sku"]: i for i in json.loads(self.cli("feed"))["items"]}
        self.assertEqual(feed["MUG-STONE"]["quantity"], 24)
        self.assertEqual(json.loads(self.cli("valuation"))["total_value"], "50.40")

    def test_receipts_report(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        report = json.loads(self.cli("report", "receipts", "--month", "2026-11"))
        self.assertEqual((report["units"], report["value"]), (24, "50.40"))

    def test_erp_export_prints_one_record_per_line(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        lines = self.cli("erp-export").splitlines()
        self.assertEqual([json.loads(line)["record"] for line in lines], ["STOCK"])

    def test_replenish_and_low_stock(self):
        self.assertIn("MUG-STONE", [s["sku"] for s in json.loads(self.cli("replenish"))])
        self.assertIn("MUG-STONE", json.loads(self.cli("low-stock"))["raised"])

    def test_count_sheet(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        sheet = json.loads(self.cli("count-sheet", "A-01-01"))
        self.assertEqual([(r["sku"], r["expected"]) for r in sheet["lots"]], [("MUG-STONE", 24)])

    def test_putaway(self):
        self.assertEqual(json.loads(self.cli("putaway", "--sku", "MUG-STONE", "--quantity", "20"))["location"],
                         "B-01-01")

    def test_movement_summary(self):
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "24", "--cost", "2.10")
        rows = json.loads(self.cli("report", "movements", "--month", "2026-11"))["rows"]
        self.assertEqual(rows, [{"sku": "MUG-STONE", "kind": "receipt", "units": 24, "lines": 1}])

    def test_exit_codes(self):
        self.cli("order", "--reference", "W-1", "--line", "MUG-STONE", expect=2)
        self.cli("stock", "NOPE", expect=3)
        self.cli("receive", "--sku", "MUG-STONE", "--location", "A-01-01", "--quantity", "2", "--cost", "2.10")
        self.cli("move", "lot_0001", "--to", "A-01-02", "--quantity", "3", expect=4)
        self.cli("report", "receipts", "--month", "Nov", expect=2)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_erp.py <<'EOF'
import unittest

from tests.helpers import seeded, stock


def records(service, kind):
    return [r for r in service.erp_records() if r["record"] == kind]


class ErpStockRecordTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_one_record_per_material_in_stock(self):
        stock(self.service, "MUG-STONE", 10)
        stock(self.service, "MUG-STONE", 5, location="B-01-01")
        stock(self.service, "BOWL-STONE", 3, location="A-02-01")
        self.assertEqual([(r["material"], r["quantity"]) for r in records(self.service, "STOCK")],
                         [("BOWL-STONE", 3), ("MUG-STONE", 15)])

    def test_record_layout(self):
        stock(self.service, "MUG-STONE", 10)
        self.assertEqual(records(self.service, "STOCK"), [
            {"record": "STOCK", "plant": "HP01", "material": "MUG-STONE", "quantity": 10, "date": "2026-11-02"}])

    def test_plant_from_settings(self):
        service = seeded(environ={"STOCKROOM_WAREHOUSE": "HP02"})
        stock(service, "MUG-STONE", 10)
        self.assertEqual(records(service, "STOCK")[0]["plant"], "HP02")

    def test_reserved_stock_is_still_on_hand(self):
        stock(self.service, "MUG-STONE", 10)
        self.service.place_order("W-1", [("MUG-STONE", 4)])
        self.assertEqual(records(self.service, "STOCK")[0]["quantity"], 10)

    def test_empty_materials_are_not_sent(self):
        lot = stock(self.service, "MUG-STONE", 10)
        self.service.record_count(lot.id, 0, counter="sipho")
        self.assertEqual(records(self.service, "STOCK"), [])


class ErpPurchaseOrderRecordTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_open_order(self):
        self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.assertEqual(records(self.service, "PO"), [
            {"record": "PO", "plant": "HP01", "po": "po_0001", "status": "OPEN", "open_quantity": 96,
             "date": "2026-11-02"}])

    def test_partly_received(self):
        po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.service.receive_purchase_order(po.id, [("MUG-STONE", 40, "B-01-01")])
        self.assertEqual([(r["status"], r["open_quantity"]) for r in records(self.service, "PO")], [("OPEN", 56)])

    def test_received_is_closed(self):
        po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.service.receive_purchase_order(po.id, [("MUG-STONE", 96, "B-01-01")])
        self.assertEqual([(r["status"], r["open_quantity"]) for r in records(self.service, "PO")], [("CLOSED", 0)])

    def test_cancelled(self):
        po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.service.cancel_purchase_order(po.id)
        self.assertEqual([r["status"] for r in records(self.service, "PO")], ["CANCELLED"])

    def test_stock_records_come_first(self):
        stock(self.service, "MUG-STONE", 10)
        self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.assertEqual([r["record"] for r in self.service.erp_records()], ["STOCK", "PO"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_feed.py <<'EOF'
import unittest

from tests.helpers import api, seeded, stock


def items(service):
    _, body = api(service, "GET", "/storefront/feed")
    return {item["sku"]: item for item in body["items"]}


class StorefrontFeedTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_one_item_per_active_product(self):
        feed = items(self.service)
        self.assertNotIn("VASE-GLASS", feed)
        self.assertEqual(len(feed), 8)

    def test_item_fields(self):
        _, body = api(self.service, "GET", "/storefront/feed")
        self.assertEqual(body["generated_on"], "2026-11-02")
        self.assertEqual(sorted(body["items"][0]), ["in_stock", "quantity", "sku", "title"])

    def test_items_in_sku_order(self):
        _, body = api(self.service, "GET", "/storefront/feed")
        skus = [item["sku"] for item in body["items"]]
        self.assertEqual(skus, sorted(skus))

    def test_out_of_stock_when_nothing_received(self):
        self.assertEqual(items(self.service)["BOWL-STONE"], {
            "sku": "BOWL-STONE", "title": "Stoneware bowl", "quantity": 0, "in_stock": False})

    def test_quantity_sums_lots(self):
        stock(self.service, "BOWL-STONE", 10)
        stock(self.service, "BOWL-STONE", 5, location="B-02-01")
        self.assertEqual(items(self.service)["BOWL-STONE"]["quantity"], 15)
        self.assertIs(items(self.service)["BOWL-STONE"]["in_stock"], True)

    def test_reservations_come_off(self):
        stock(self.service, "BOWL-STONE", 10)
        self.service.place_order("W-2001", [("BOWL-STONE", 3)])
        self.assertEqual(items(self.service)["BOWL-STONE"]["quantity"], 7)

    def test_cancelled_order_gives_stock_back(self):
        stock(self.service, "BOWL-STONE", 10)
        order = self.service.place_order("W-2001", [("BOWL-STONE", 3)])
        self.service.cancel_order(order.id)
        self.assertEqual(items(self.service)["BOWL-STONE"]["quantity"], 10)

    def test_never_below_zero(self):
        lot = stock(self.service, "BOWL-STONE", 10)
        self.service.place_order("W-2001", [("BOWL-STONE", 8)])
        self.service.record_count(lot.id, 5, counter="sipho")
        self.assertEqual(items(self.service)["BOWL-STONE"], {
            "sku": "BOWL-STONE", "title": "Stoneware bowl", "quantity": 0, "in_stock": False})

    def test_deactivated_product_leaves_feed(self):
        stock(self.service, "THROW-WOOL", 4)
        self.service.deactivate_product("THROW-WOOL")
        self.assertNotIn("THROW-WOOL", items(self.service))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_holds.py <<'EOF'
import unittest

from stockroom.errors import Conflict, NotFound, ValidationError
from tests.helpers import api, seeded, stock

HOLD_FIELDS = ["id", "lot_id", "note", "placed_on", "reason", "released_on"]


class PlaceHoldTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.lot = stock(self.service, "MUG-STONE", 24, location="A-01-02")

    def test_place_hold(self):
        status, body = api(self.service, "POST", f"/lots/{self.lot.id}/holds", {"reason": "damaged", "note": "chips"})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), HOLD_FIELDS)
        self.assertEqual(body, {"id": "hold_0001", "lot_id": self.lot.id, "reason": "damaged", "note": "chips",
                                "placed_on": "2026-11-02", "released_on": None})

    def test_note_is_optional(self):
        _, body = api(self.service, "POST", f"/lots/{self.lot.id}/holds", {"reason": "recall"})
        self.assertEqual(body["note"], "")

    def test_unknown_reason_rejected(self):
        status, body = api(self.service, "POST", f"/lots/{self.lot.id}/holds", {"reason": "bored"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_reason"))

    def test_one_open_hold_per_lot(self):
        self.service.place_hold(self.lot.id, reason="damaged")
        with self.assertRaises(Conflict):
            self.service.place_hold(self.lot.id, reason="recall")

    def test_unknown_lot(self):
        with self.assertRaises(NotFound):
            self.service.place_hold("lot_0404", reason="damaged")

    def test_lot_shows_open_hold(self):
        hold = self.service.place_hold(self.lot.id, reason="count", note="recount A-01-02")
        _, body = api(self.service, "GET", f"/lots/{self.lot.id}")
        self.assertEqual(body["hold"]["id"], hold.id)
        self.assertEqual(body["hold"]["reason"], "count")

    def test_hold_leaves_lot_where_it_is(self):
        self.service.place_hold(self.lot.id, reason="damaged")
        _, body = api(self.service, "GET", f"/lots/{self.lot.id}")
        self.assertEqual((body["location"], body["quantity"]), ("A-01-02", 24))

    def test_service_rejects_bad_reason(self):
        with self.assertRaises(ValidationError):
            self.service.place_hold(self.lot.id, reason="")


class ReleaseHoldTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.lot = stock(self.service, "MUG-STONE", 24)
        self.hold = self.service.place_hold(self.lot.id, reason="inspection")

    def test_release(self):
        self.service.clock.advance(2)
        status, body = api(self.service, "POST", f"/holds/{self.hold.id}/release")
        self.assertEqual(status, 200)
        self.assertEqual(body["released_on"], "2026-11-04")

    def test_lot_hold_is_null_after_release(self):
        self.service.release_hold(self.hold.id)
        _, body = api(self.service, "GET", f"/lots/{self.lot.id}")
        self.assertIsNone(body["hold"])

    def test_release_twice_is_a_conflict(self):
        self.service.release_hold(self.hold.id)
        status, body = api(self.service, "POST", f"/holds/{self.hold.id}/release")
        self.assertEqual((status, body["error"]["code"]), (409, "already_released"))

    def test_can_hold_again_after_release(self):
        self.service.release_hold(self.hold.id)
        again = self.service.place_hold(self.lot.id, reason="damaged")
        self.assertEqual(again.id, "hold_0002")

    def test_unknown_hold_is_404(self):
        status, _ = api(self.service, "POST", "/holds/hold_0099/release")
        self.assertEqual(status, 404)


class InspectionOnReceiptTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_inspected_supplier_lots_go_on_hold(self):
        lot = stock(self.service, "KETTLE-STEEL", 14, location="A-03-02", cost="18.40")
        _, body = api(self.service, "GET", f"/lots/{lot.id}")
        self.assertEqual(body["hold"]["reason"], "inspection")
        self.assertEqual(body["hold"]["note"], "supplier inspected on receipt")

    def test_other_suppliers_do_not(self):
        lot = stock(self.service, "MUG-STONE", 14)
        _, body = api(self.service, "GET", f"/lots/{lot.id}")
        self.assertIsNone(body["hold"])

    def test_purchase_order_deliveries_too(self):
        po = self.service.create_purchase_order("sup_02", [("PAN-CAST", 12, "11.00")])
        lots = self.service.receive_purchase_order(po.id, [("PAN-CAST", 12, "B-01-02")])
        _, body = api(self.service, "GET", f"/lots/{lots[0].id}")
        self.assertEqual(body["hold"]["reason"], "inspection")


class CountSheetTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_lists_lots_in_the_bin(self):
        stock(self.service, "MUG-STONE", 24, location="A-01-02")
        stock(self.service, "BOWL-STONE", 10, location="A-01-02")
        stock(self.service, "BOWL-STONE", 7, location="A-02-01")
        status, body = api(self.service, "GET", "/locations/A-01-02/count-sheet")
        self.assertEqual(status, 200)
        self.assertEqual(body["zone"], "pick")
        self.assertEqual([(r["sku"], r["expected"]) for r in body["lots"]], [("BOWL-STONE", 10), ("MUG-STONE", 24)])

    def test_flags_held_lots(self):
        first = stock(self.service, "MUG-STONE", 24, location="A-01-02")
        stock(self.service, "BOWL-STONE", 10, location="A-01-02")
        self.service.place_hold(first.id, reason="damaged")
        _, body = api(self.service, "GET", "/locations/A-01-02/count-sheet")
        flags = {r["lot_id"]: r["on_hold"] for r in body["lots"]}
        self.assertEqual(flags, {"lot_0001": True, "lot_0002": False})

    def test_empty_lots_are_left_off(self):
        lot = stock(self.service, "MUG-STONE", 2, location="A-01-02")
        self.service.record_count(lot.id, 0, counter="sipho")
        _, body = api(self.service, "GET", "/locations/A-01-02/count-sheet")
        self.assertEqual(body["lots"], [])

    def test_unknown_location(self):
        status, _ = api(self.service, "GET", "/locations/Q-1/count-sheet")
        self.assertEqual(status, 404)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_low_stock.py <<'EOF'
import unittest

from tests.helpers import api, seeded, stock


class LowStockTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        for sku in ("BOWL-STONE", "CANDLE-SOY", "LAMP-RATTAN", "MUG-STONE", "TEA-ROOIBOS", "THROW-WOOL"):
            stock(self.service, sku, 50, location="B-02-01")

    def test_alerts_products_under_their_level(self):
        self.assertEqual(self.service.run_low_stock_alerts(), ["KETTLE-STEEL", "PAN-CAST"])

    def test_at_the_level_is_fine(self):
        self.service.place_order("W-9001", [("BOWL-STONE", 40)])
        self.assertNotIn("BOWL-STONE", self.service.run_low_stock_alerts())

    def test_reservations_count(self):
        self.service.place_order("W-9001", [("BOWL-STONE", 41)])
        self.assertIn("BOWL-STONE", self.service.run_low_stock_alerts())

    def test_once_a_day(self):
        self.service.run_low_stock_alerts()
        self.assertEqual(self.service.run_low_stock_alerts(), [])

    def test_again_the_next_day(self):
        self.service.run_low_stock_alerts()
        self.service.clock.advance(1)
        self.assertEqual(self.service.run_low_stock_alerts(), ["KETTLE-STEEL", "PAN-CAST"])

    def test_body_and_recipient(self):
        self.service.place_order("W-9001", [("THROW-WOOL", 47)])
        self.service.run_low_stock_alerts()
        _, body = api(self.service, "POST", "/alerts/low-stock/run")
        alerts = {a["sku"]: a for a in body["alerts"]}
        self.assertEqual(body["raised"], [])
        self.assertEqual(alerts["THROW-WOOL"]["body"], "Wool throw (THROW-WOOL) is running low: 3 left to sell, "
                                                       "alert level 4.")
        self.assertEqual(alerts["THROW-WOOL"]["recipient"], "merchandising@harbourandpine.example")

    def test_recipient_from_settings(self):
        service = seeded(environ={"STOCKROOM_ALERTS_TO": "buyers@harbourandpine.example"})
        service.run_low_stock_alerts()
        _, body = api(service, "POST", "/alerts/low-stock/run")
        self.assertEqual({a["recipient"] for a in body["alerts"]}, {"buyers@harbourandpine.example"})

    def test_inactive_products_are_quiet(self):
        self.assertNotIn("VASE-GLASS", self.service.run_low_stock_alerts())


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_money_dates.py <<'EOF'
import datetime
import unittest
from decimal import Decimal

from stockroom.dates import from_iso, iso, month_bounds, parse_month
from stockroom.money import cents, format_amount, to_decimal, total


class MoneyTest(unittest.TestCase):
    def test_floats_refused(self):
        with self.assertRaises(TypeError):
            to_decimal(2.1)

    def test_strings_and_ints(self):
        self.assertEqual(to_decimal("2.10"), Decimal("2.10"))
        self.assertEqual(to_decimal(3), Decimal("3"))

    def test_garbage(self):
        with self.assertRaises(ValueError):
            to_decimal("two")

    def test_cents_round_half_up(self):
        self.assertEqual(cents("2.345"), Decimal("2.35"))
        self.assertEqual(cents("2.344"), Decimal("2.34"))

    def test_format(self):
        self.assertEqual(format_amount(Decimal("4")), "4.00")

    def test_total(self):
        self.assertEqual(total(["1.10", "2.20", Decimal("0.05")]), Decimal("3.35"))


class DatesTest(unittest.TestCase):
    def test_parse_month(self):
        self.assertEqual(parse_month("2026-11"), datetime.date(2026, 11, 1))

    def test_parse_month_rejects_text(self):
        with self.assertRaises(ValueError):
            parse_month("Nov 2026")

    def test_parse_month_rejects_month_13(self):
        with self.assertRaises(ValueError):
            parse_month("2026-13")

    def test_bounds_of_november(self):
        self.assertEqual(month_bounds(datetime.date(2026, 11, 1)), (datetime.date(2026, 11, 1), datetime.date(2026, 11, 30)))

    def test_bounds_of_december(self):
        self.assertEqual(month_bounds(datetime.date(2026, 12, 1))[1], datetime.date(2026, 12, 31))

    def test_bounds_of_a_leap_february(self):
        self.assertEqual(month_bounds(datetime.date(2028, 2, 1))[1], datetime.date(2028, 2, 29))

    def test_iso_round_trip(self):
        self.assertEqual(from_iso(iso(datetime.date(2026, 11, 2))), datetime.date(2026, 11, 2))
        self.assertIsNone(iso(None))
        self.assertIsNone(from_iso(None))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_moves.py <<'EOF'
import unittest

from stockroom.errors import Conflict, NotFound, ValidationError
from stockroom.repos import holds, lots, movements
from tests.helpers import api, seeded, stock


class MoveTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.lot = stock(self.service, "BOWL-STONE", 20, location="B-01-01", cost="3.10")

    def test_whole_lot_changes_bin(self):
        moved = self.service.move_lot(self.lot.id, to="A-02-01", quantity=20)
        self.assertEqual((moved.id, moved.location, moved.quantity), (self.lot.id, "A-02-01", 20))

    def test_part_of_a_lot_splits(self):
        split = self.service.move_lot(self.lot.id, to="A-02-01", quantity=6)
        self.assertEqual((split.id, split.location, split.quantity), ("lot_0002", "A-02-01", 6))
        self.assertEqual(lots.get(self.service.conn, self.lot.id).quantity, 14)

    def test_split_keeps_cost_and_receipt_date(self):
        split = self.service.move_lot(self.lot.id, to="A-02-01", quantity=6)
        self.assertEqual((split.unit_cost, split.received_on), (self.lot.unit_cost, self.lot.received_on))

    def test_ledger_lines(self):
        split = self.service.move_lot(self.lot.id, to="A-02-01", quantity=6)
        out = movements.for_lot(self.service.conn, self.lot.id)[-1]
        into = movements.for_lot(self.service.conn, split.id)[-1]
        self.assertEqual((out.kind, out.quantity, out.reference), ("move_out", -6, "B-01-01>A-02-01"))
        self.assertEqual((into.kind, into.quantity), ("move_in", 6))

    def test_same_bin_rejected(self):
        with self.assertRaises(ValidationError):
            self.service.move_lot(self.lot.id, to="B-01-01", quantity=1)

    def test_more_than_the_lot_rejected(self):
        with self.assertRaises(Conflict):
            self.service.move_lot(self.lot.id, to="A-02-01", quantity=21)

    def test_zero_rejected(self):
        with self.assertRaises(ValidationError):
            self.service.move_lot(self.lot.id, to="A-02-01", quantity=0)

    def test_unknown_destination(self):
        with self.assertRaises(NotFound):
            self.service.move_lot(self.lot.id, to="Z-1", quantity=1)

    def test_split_of_held_lot_is_held_too(self):
        self.service.place_hold(self.lot.id, reason="damaged")
        split = self.service.move_lot(self.lot.id, to="A-02-01", quantity=6)
        hold = holds.open_for_lot(self.service.conn, split.id)
        self.assertEqual((hold.reason, hold.note), ("damaged", f"split from {self.lot.id}"))

    def test_whole_move_keeps_hold(self):
        self.service.place_hold(self.lot.id, reason="recall")
        self.service.move_lot(self.lot.id, to="A-02-01", quantity=20)
        self.assertIsNotNone(holds.open_for_lot(self.service.conn, self.lot.id))

    def test_api_move(self):
        status, body = api(self.service, "POST", f"/lots/{self.lot.id}/move", {"to": "A-02-01", "quantity": 5})
        self.assertEqual(status, 200)
        self.assertEqual((body["location"], body["quantity"]), ("A-02-01", 5))

    def test_api_move_requires_destination(self):
        status, body = api(self.service, "POST", f"/lots/{self.lot.id}/move", {"quantity": 5})
        self.assertEqual((status, body["error"]["field"]), (400, "to"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_orders.py <<'EOF'
import unittest

from stockroom.errors import Conflict, NotFound, ValidationError
from stockroom.repos import reservations
from tests.helpers import api, seeded, stock

ORDER_FIELDS = ["id", "lines", "placed_on", "reference", "status"]


class PlaceOrderTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        stock(self.service, "MUG-STONE", 30)
        stock(self.service, "BOWL-STONE", 10, location="A-01-02")

    def test_reserves_when_stock_is_there(self):
        order = self.service.place_order("W-3001", [("MUG-STONE", 4), ("BOWL-STONE", 2)])
        self.assertEqual(order.status, "reserved")
        self.assertEqual([(r.sku, r.quantity) for r in reservations.for_order(self.service.conn, order.id)],
                         [("MUG-STONE", 4), ("BOWL-STONE", 2)])

    def test_backordered_when_a_line_is_short(self):
        order = self.service.place_order("W-3001", [("MUG-STONE", 4), ("BOWL-STONE", 11)])
        self.assertEqual(order.status, "backordered")

    def test_backordered_order_reserves_nothing(self):
        order = self.service.place_order("W-3001", [("MUG-STONE", 4), ("BOWL-STONE", 11)])
        self.assertEqual(reservations.for_order(self.service.conn, order.id), [])

    def test_out_of_stock_product_is_backordered(self):
        self.assertEqual(self.service.place_order("W-3001", [("THROW-WOOL", 1)]).status, "backordered")

    def test_earlier_reservations_count(self):
        self.service.place_order("W-3001", [("BOWL-STONE", 8)])
        self.assertEqual(self.service.place_order("W-3002", [("BOWL-STONE", 3)]).status, "backordered")
        self.assertEqual(self.service.place_order("W-3003", [("BOWL-STONE", 2)]).status, "reserved")

    def test_exact_fit_is_reserved(self):
        self.assertEqual(self.service.place_order("W-3001", [("BOWL-STONE", 10)]).status, "reserved")

    def test_stock_in_several_bins_counts(self):
        stock(self.service, "BOWL-STONE", 5, location="B-02-01")
        self.assertEqual(self.service.place_order("W-3001", [("BOWL-STONE", 14)]).status, "reserved")

    def test_same_sku_twice_is_merged(self):
        order = self.service.place_order("W-3001", [("MUG-STONE", 2), ("MUG-STONE", 3)])
        self.assertEqual([(l.sku, l.quantity) for l in order.lines], [("MUG-STONE", 5)])

    def test_duplicate_reference(self):
        self.service.place_order("W-3001", [("MUG-STONE", 2)])
        with self.assertRaises(Conflict):
            self.service.place_order("W-3001", [("MUG-STONE", 2)])

    def test_inactive_product(self):
        with self.assertRaises(ValidationError):
            self.service.place_order("W-3001", [("VASE-GLASS", 1)])

    def test_unknown_product(self):
        with self.assertRaises(NotFound):
            self.service.place_order("W-3001", [("NOPE", 1)])


class AllocateAndCancelTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        stock(self.service, "MUG-STONE", 5)

    def test_allocate_after_stock_arrives(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 8)])
        stock(self.service, "MUG-STONE", 5, location="B-01-01")
        self.assertEqual(self.service.allocate(order.id).status, "reserved")

    def test_allocate_still_short(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 8)])
        self.assertEqual(self.service.allocate(order.id).status, "backordered")

    def test_allocate_only_backordered(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 2)])
        with self.assertRaises(Conflict):
            self.service.allocate(order.id)

    def test_cancel_releases_reservations(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 2)])
        self.service.cancel_order(order.id)
        self.assertEqual(reservations.open_quantity(self.service.conn, "MUG-STONE"), 0)

    def test_cancel_shipped_order(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 2)])
        self.service.confirm_pick_list(self.service.build_pick_list(order.id).id)
        with self.assertRaises(Conflict):
            self.service.cancel_order(order.id)

    def test_cancel_closes_open_pick_list(self):
        order = self.service.place_order("W-4001", [("MUG-STONE", 2)])
        pick_list = self.service.build_pick_list(order.id)
        self.service.cancel_order(order.id)
        _, body = api(self.service, "GET", f"/pick-lists/{pick_list.id}")
        self.assertEqual(body["status"], "cancelled")


class OrderApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        stock(self.service, "MUG-STONE", 30)

    def test_create(self):
        status, body = api(self.service, "POST", "/orders",
                           {"reference": "W-5001", "lines": [{"sku": "MUG-STONE", "quantity": 3}]})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), ORDER_FIELDS)
        self.assertEqual(body["lines"], [{"sku": "MUG-STONE", "quantity": 3, "reserved": 3}])

    def test_backordered_lines_show_nothing_reserved(self):
        _, body = api(self.service, "POST", "/orders",
                      {"reference": "W-5001", "lines": [{"sku": "MUG-STONE", "quantity": 31}]})
        self.assertEqual((body["status"], body["lines"][0]["reserved"]), ("backordered", 0))

    def test_lines_required(self):
        status, body = api(self.service, "POST", "/orders", {"reference": "W-5001", "lines": []})
        self.assertEqual(status, 400)

    def test_quantity_must_be_positive(self):
        status, body = api(self.service, "POST", "/orders",
                           {"reference": "W-5001", "lines": [{"sku": "MUG-STONE", "quantity": 0}]})
        self.assertEqual((status, body["error"]["field"]), (400, "quantity"))

    def test_list_backordered(self):
        self.service.place_order("W-5001", [("MUG-STONE", 40)])
        self.service.place_order("W-5002", [("MUG-STONE", 4)])
        _, body = api(self.service, "GET", "/orders")
        self.assertEqual([o["reference"] for o in body["orders"]], ["W-5001"])

    def test_list_by_status(self):
        self.service.place_order("W-5002", [("MUG-STONE", 4)])
        _, body = api(self.service, "GET", "/orders", query={"status": "reserved"})
        self.assertEqual([o["reference"] for o in body["orders"]], ["W-5002"])

    def test_list_bad_status(self):
        status, _ = api(self.service, "GET", "/orders", query={"status": "lost"})
        self.assertEqual(status, 400)

    def test_cancel_endpoint(self):
        order = self.service.place_order("W-5002", [("MUG-STONE", 4)])
        status, body = api(self.service, "POST", f"/orders/{order.id}/cancel")
        self.assertEqual((status, body["status"]), (200, "cancelled"))
        self.assertEqual(body["lines"][0]["reserved"], 0)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_picking.py <<'EOF'
import unittest

from stockroom.errors import Conflict
from stockroom.repos import lots, movements, orders, reservations
from tests.helpers import api, seeded, stock


class PickListTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_oldest_lot_first(self):
        old = stock(self.service, "MUG-STONE", 10, location="B-01-01")
        self.service.clock.advance(3)
        stock(self.service, "MUG-STONE", 10, location="A-01-01")
        order = self.service.place_order("W-6001", [("MUG-STONE", 4)])
        pick_list = self.service.build_pick_list(order.id)
        self.assertEqual([(l.lot_id, l.location, l.quantity) for l in pick_list.lines], [(old.id, "B-01-01", 4)])

    def test_splits_across_lots(self):
        first = stock(self.service, "MUG-STONE", 3, location="B-01-01")
        second = stock(self.service, "MUG-STONE", 10, location="A-01-01")
        order = self.service.place_order("W-6001", [("MUG-STONE", 5)])
        pick_list = self.service.build_pick_list(order.id)
        self.assertEqual([(l.lot_id, l.quantity) for l in pick_list.lines], [(first.id, 3), (second.id, 2)])

    def test_same_day_lots_in_id_order(self):
        first = stock(self.service, "MUG-STONE", 4, location="A-01-02")
        stock(self.service, "MUG-STONE", 4, location="A-01-01")
        order = self.service.place_order("W-6001", [("MUG-STONE", 4)])
        self.assertEqual(self.service.build_pick_list(order.id).lines[0].lot_id, first.id)

    def test_skips_empty_lots(self):
        empty = stock(self.service, "MUG-STONE", 2, location="B-01-01")
        self.service.record_count(empty.id, 0, counter="sipho")
        full = stock(self.service, "MUG-STONE", 10, location="A-01-01")
        order = self.service.place_order("W-6001", [("MUG-STONE", 4)])
        self.assertEqual([l.lot_id for l in self.service.build_pick_list(order.id).lines], [full.id])

    def test_several_lines(self):
        stock(self.service, "MUG-STONE", 10)
        stock(self.service, "BOWL-STONE", 10, location="A-02-01")
        order = self.service.place_order("W-6001", [("MUG-STONE", 2), ("BOWL-STONE", 1)])
        pick_list = self.service.build_pick_list(order.id)
        self.assertEqual([(l.sku, l.location, l.quantity) for l in pick_list.lines],
                         [("MUG-STONE", "A-01-01", 2), ("BOWL-STONE", "A-02-01", 1)])

    def test_order_moves_to_picking(self):
        stock(self.service, "MUG-STONE", 10)
        order = self.service.place_order("W-6001", [("MUG-STONE", 2)])
        self.service.build_pick_list(order.id)
        self.assertEqual(orders.get(self.service.conn, order.id).status, "picking")

    def test_only_reserved_orders(self):
        order = self.service.place_order("W-6001", [("MUG-STONE", 2)])
        with self.assertRaises(Conflict):
            self.service.build_pick_list(order.id)

    def test_short_bins_are_a_conflict(self):
        lot = stock(self.service, "MUG-STONE", 10)
        order = self.service.place_order("W-6001", [("MUG-STONE", 8)])
        self.service.record_count(lot.id, 6, counter="sipho")
        with self.assertRaises(Conflict):
            self.service.build_pick_list(order.id)

    def test_pick_list_api(self):
        stock(self.service, "MUG-STONE", 10)
        order = self.service.place_order("W-6001", [("MUG-STONE", 2)])
        status, body = api(self.service, "POST", f"/orders/{order.id}/pick-list")
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), ["confirmed_on", "created_on", "id", "lines", "order_id", "status"])
        self.assertEqual(body["lines"], [{"sku": "MUG-STONE", "lot_id": "lot_0001", "location": "A-01-01",
                                          "quantity": 2}])


class ConfirmTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.lot = stock(self.service, "MUG-STONE", 10)
        self.order = self.service.place_order("W-7001", [("MUG-STONE", 3)])
        self.pick_list = self.service.build_pick_list(self.order.id)

    def test_units_leave_the_lot(self):
        self.service.confirm_pick_list(self.pick_list.id)
        self.assertEqual(lots.get(self.service.conn, self.lot.id).quantity, 7)

    def test_pick_in_ledger(self):
        self.service.confirm_pick_list(self.pick_list.id)
        last = movements.for_lot(self.service.conn, self.lot.id)[-1]
        self.assertEqual((last.kind, last.quantity, last.reference), ("pick", -3, self.pick_list.id))

    def test_reservations_close(self):
        self.service.confirm_pick_list(self.pick_list.id)
        self.assertEqual(reservations.open_quantity(self.service.conn, "MUG-STONE"), 0)

    def test_order_ships(self):
        confirmed = self.service.confirm_pick_list(self.pick_list.id)
        self.assertEqual(confirmed.status, "confirmed")
        self.assertEqual(orders.get(self.service.conn, self.order.id).status, "shipped")

    def test_confirm_twice(self):
        self.service.confirm_pick_list(self.pick_list.id)
        with self.assertRaises(Conflict):
            self.service.confirm_pick_list(self.pick_list.id)

    def test_lot_emptied_meanwhile(self):
        self.service.record_count(self.lot.id, 1, counter="sipho")
        with self.assertRaises(Conflict):
            self.service.confirm_pick_list(self.pick_list.id)
        self.assertEqual(lots.get(self.service.conn, self.lot.id).quantity, 1)

    def test_confirm_api(self):
        self.service.clock.advance(1)
        status, body = api(self.service, "POST", f"/pick-lists/{self.pick_list.id}/confirm")
        self.assertEqual((status, body["status"], body["confirmed_on"]), (200, "confirmed", "2026-11-03"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_purchasing.py <<'EOF'
import unittest

from stockroom.errors import Conflict, ValidationError
from stockroom.repos import lots, purchase_orders
from tests.helpers import api, seeded

PO_FIELDS = ["expected_on", "id", "lines", "ordered_on", "status", "supplier_id"]


class PurchaseOrderTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_create(self):
        po = self.service.create_purchase_order("sup_03", [("LAMP-RATTAN", 60, "21.50"), ("THROW-WOOL", 36, "17.00")])
        self.assertEqual((po.id, po.status, len(po.lines)), ("po_0001", "open", 2))

    def test_expected_after_lead_time(self):
        po = self.service.create_purchase_order("sup_03", [("LAMP-RATTAN", 60, "21.50")])
        self.assertEqual(po.expected_on.isoformat(), "2026-11-12")

    def test_wrong_supplier(self):
        with self.assertRaises(ValidationError):
            self.service.create_purchase_order("sup_01", [("LAMP-RATTAN", 60, "21.50")])

    def test_no_lines(self):
        with self.assertRaises(ValidationError):
            self.service.create_purchase_order("sup_01", [])

    def test_api_create(self):
        status, body = api(self.service, "POST", "/purchase-orders", {
            "supplier_id": "sup_01", "lines": [{"sku": "MUG-STONE", "quantity": 96, "unit_cost": "2.10"}]})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), PO_FIELDS)
        self.assertEqual(body["lines"], [{"id": "pol_0001", "sku": "MUG-STONE", "quantity": 96, "unit_cost": "2.10",
                                          "received": 0, "outstanding": 96}])

    def test_api_requires_cost(self):
        status, body = api(self.service, "POST", "/purchase-orders", {
            "supplier_id": "sup_01", "lines": [{"sku": "MUG-STONE", "quantity": 96}]})
        self.assertEqual((status, body["error"]["field"]), (400, "unit_cost"))

    def test_list_open(self):
        self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        second = self.service.create_purchase_order("sup_01", [("BOWL-STONE", 72, "3.10")])
        self.service.cancel_purchase_order(second.id)
        _, body = api(self.service, "GET", "/purchase-orders")
        self.assertEqual([po["id"] for po in body["purchase_orders"]], ["po_0001"])

    def test_cancel(self):
        po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.assertEqual(self.service.cancel_purchase_order(po.id).status, "cancelled")
        with self.assertRaises(Conflict):
            self.service.cancel_purchase_order(po.id)


class ReceivingTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10"), ("BOWL-STONE", 72, "3.10")])

    def test_full_delivery_closes_the_order(self):
        self.service.receive_purchase_order(self.po.id, [("MUG-STONE", 96, "B-01-01"), ("BOWL-STONE", 72, "B-01-02")])
        self.assertEqual(purchase_orders.get(self.service.conn, self.po.id).status, "received")

    def test_lots_at_line_cost(self):
        received = self.service.receive_purchase_order(self.po.id, [("MUG-STONE", 96, "B-01-01")])
        lot = lots.get(self.service.conn, received[0].id)
        self.assertEqual((lot.sku, lot.quantity, str(lot.unit_cost), lot.location), ("MUG-STONE", 96, "2.10", "B-01-01"))

    def test_partial_delivery_keeps_it_open(self):
        self.service.receive_purchase_order(self.po.id, [("MUG-STONE", 96, "B-01-01"), ("BOWL-STONE", 40, "B-01-02")])
        po = purchase_orders.get(self.service.conn, self.po.id)
        self.assertEqual(po.status, "open")

    def test_two_deliveries_close_it(self):
        self.service.receive_purchase_order(self.po.id, [("MUG-STONE", 96, "B-01-01"), ("BOWL-STONE", 40, "B-01-02")])
        self.service.receive_purchase_order(self.po.id, [("BOWL-STONE", 32, "B-01-02")])
        self.assertEqual(purchase_orders.get(self.service.conn, self.po.id).status, "received")

    def test_document_shows_received_and_outstanding(self):
        self.service.receive_purchase_order(self.po.id, [("BOWL-STONE", 40, "B-01-02")])
        _, body = api(self.service, "GET", f"/purchase-orders/{self.po.id}")
        self.assertEqual([(l["sku"], l["received"], l["outstanding"]) for l in body["lines"]],
                         [("MUG-STONE", 0, 96), ("BOWL-STONE", 40, 32)])

    def test_sku_not_on_the_order(self):
        with self.assertRaises(ValidationError):
            self.service.receive_purchase_order(self.po.id, [("CANDLE-SOY", 10, "B-01-01")])

    def test_closed_order_takes_nothing(self):
        self.service.cancel_purchase_order(self.po.id)
        with self.assertRaises(Conflict):
            self.service.receive_purchase_order(self.po.id, [("MUG-STONE", 1, "B-01-01")])

    def test_api_receive(self):
        status, body = api(self.service, "POST", f"/purchase-orders/{self.po.id}/receipts",
                           {"lines": [{"sku": "MUG-STONE", "quantity": 50, "location": "B-01-01"}]})
        self.assertEqual(status, 201)
        self.assertEqual(body["purchase_order"]["status"], "open")
        self.assertEqual([(l["sku"], l["quantity"]) for l in body["lots"]], [("MUG-STONE", 50)])

    def test_api_receive_needs_location(self):
        status, body = api(self.service, "POST", f"/purchase-orders/{self.po.id}/receipts",
                           {"lines": [{"sku": "MUG-STONE", "quantity": 50}]})
        self.assertEqual((status, body["error"]["field"]), (400, "location"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_putaway.py <<'EOF'
import unittest

from stockroom.errors import Conflict, ValidationError
from stockroom.inventory.putaway import bin_loads
from tests.helpers import api, seeded, stock


class PutawayTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_emptiest_bulk_bin_for_a_new_sku(self):
        stock(self.service, "BOWL-STONE", 50, location="B-01-01")
        self.assertEqual(self.service.suggest_bin("MUG-STONE", 40)["location"], "B-01-02")

    def test_pick_face_that_already_holds_it(self):
        stock(self.service, "MUG-STONE", 30, location="A-02-02")
        suggestion = self.service.suggest_bin("MUG-STONE", 40)
        self.assertEqual((suggestion["location"], suggestion["reason"]), ("A-02-02", "pick face already holds it"))

    def test_full_pick_face_falls_back_to_bulk(self):
        stock(self.service, "MUG-STONE", 190, location="A-02-02")
        self.assertEqual(self.service.suggest_bin("MUG-STONE", 40)["location"], "B-01-01")

    def test_every_lot_takes_room(self):
        lot = stock(self.service, "BOWL-STONE", 150, location="B-01-01")
        self.service.place_hold(lot.id, reason="damaged")
        self.assertEqual(bin_loads(self.service.conn)["B-01-01"], 150)

    def test_no_room_anywhere(self):
        for code in ("B-01-01", "B-01-02", "B-02-01"):
            stock(self.service, "BOWL-STONE", 190, location=code)
        with self.assertRaises(Conflict):
            self.service.suggest_bin("MUG-STONE", 40)

    def test_zero_quantity(self):
        with self.assertRaises(ValidationError):
            self.service.suggest_bin("MUG-STONE", 0)

    def test_api(self):
        status, body = api(self.service, "GET", "/putaway", query={"sku": "MUG-STONE", "quantity": "12"})
        self.assertEqual(status, 200)
        self.assertEqual(body, {"sku": "MUG-STONE", "quantity": 12, "location": "B-01-01", "reason": "emptiest bulk bin"})

    def test_api_needs_a_number(self):
        status, body = api(self.service, "GET", "/putaway", query={"sku": "MUG-STONE", "quantity": "lots"})
        self.assertEqual((status, body["error"]["field"]), (400, "quantity"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_receipts_report.py <<'EOF'
import unittest

from stockroom.dates import parse_month
from tests.helpers import api, d, seeded, stock


class ReceiptsReportTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded(day=d("2026-11-10"))

    def report(self, month):
        status, body = api(self.service, "GET", "/reports/receipts", query={"month": month})
        self.assertEqual(status, 200)
        return body

    def test_lists_the_month(self):
        stock(self.service, "MUG-STONE", 96, cost="2.10")
        self.service.clock.advance(2)
        stock(self.service, "BOWL-STONE", 10, location="A-02-01", cost="3.10")
        body = self.report("2026-11")
        self.assertEqual([(r["date"], r["sku"], r["quantity"], r["value"]) for r in body["receipts"]],
                         [("2026-11-10", "MUG-STONE", 96, "201.60"), ("2026-11-12", "BOWL-STONE", 10, "31.00")])
        self.assertEqual((body["month"], body["units"], body["value"]), ("2026-11", 106, "232.60"))

    def test_other_months_are_left_out(self):
        stock(self.service, "MUG-STONE", 96, cost="2.10")
        self.service.clock.advance(30)
        stock(self.service, "BOWL-STONE", 10, location="A-02-01", cost="3.10")
        self.assertEqual([r["sku"] for r in self.report("2026-11")["receipts"]], ["MUG-STONE"])
        self.assertEqual([r["sku"] for r in self.report("2026-12")["receipts"]], ["BOWL-STONE"])

    def test_first_of_the_month_is_in(self):
        self.service.clock.advance(21)
        stock(self.service, "MUG-STONE", 5, cost="2.10")
        self.assertEqual(self.report("2026-12")["units"], 5)
        self.assertEqual(self.report("2026-11")["units"], 0)

    def test_purchase_order_receipts_carry_their_line(self):
        po = self.service.create_purchase_order("sup_01", [("MUG-STONE", 96, "2.10")])
        self.service.receive_purchase_order(po.id, [("MUG-STONE", 96, "B-01-01")])
        self.assertEqual(self.report("2026-11")["receipts"][0]["po_line_id"], "pol_0001")

    def test_unplanned_receipts_have_no_line(self):
        stock(self.service, "MUG-STONE", 5, cost="2.10")
        self.assertIsNone(self.report("2026-11")["receipts"][0]["po_line_id"])

    def test_empty_month(self):
        self.assertEqual(self.report("2026-09"), {"month": "2026-09", "receipts": [], "units": 0, "value": "0.00"})

    def test_month_is_required(self):
        status, body = api(self.service, "GET", "/reports/receipts")
        self.assertEqual((status, body["error"]["field"]), (400, "month"))

    def test_bad_month(self):
        status, body = api(self.service, "GET", "/reports/receipts", query={"month": "November"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_month"))

    def test_service_takes_first_of_month(self):
        stock(self.service, "MUG-STONE", 5, cost="2.10")
        self.assertEqual(self.service.receipts_report(parse_month("2026-11"))["units"], 5)


class MovementSummaryTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded(day=d("2026-11-10"))
        self.lot = stock(self.service, "MUG-STONE", 30, cost="2.10")
        order = self.service.place_order("W-1", [("MUG-STONE", 4)])
        self.service.confirm_pick_list(self.service.build_pick_list(order.id).id)

    def test_units_per_sku_and_kind(self):
        _, body = api(self.service, "GET", "/reports/movements", query={"month": "2026-11"})
        self.assertEqual(body, {"month": "2026-11", "rows": [
            {"sku": "MUG-STONE", "kind": "pick", "units": -4, "lines": 1},
            {"sku": "MUG-STONE", "kind": "receipt", "units": 30, "lines": 1}]})

    def test_moves_net_to_zero(self):
        self.service.move_lot(self.lot.id, to="B-01-01", quantity=6)
        rows = {r["kind"]: r["units"] for r in self.service.movement_summary(d("2026-11-01"))["rows"]}
        self.assertEqual(rows["move_in"] + rows["move_out"], 0)

    def test_other_months(self):
        self.service.clock.advance(21)
        self.service.record_count(self.lot.id, 25, counter="sipho")
        self.assertEqual([r["kind"] for r in self.service.movement_summary(d("2026-12-01"))["rows"]], ["count"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_replenishment.py <<'EOF'
import unittest

from tests.helpers import api, seeded, stock


def suggested(service):
    return {s["sku"]: s for s in service.replenishment()}


class ReplenishmentTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        for sku in ("BOWL-STONE", "CANDLE-SOY", "LAMP-RATTAN", "MUG-STONE", "TEA-ROOIBOS", "THROW-WOOL"):
            stock(self.service, sku, 200, location="B-02-01")

    def test_nothing_when_well_stocked(self):
        self.assertEqual(sorted(suggested(self.service)), ["KETTLE-STEEL", "PAN-CAST"])

    def test_suggests_reorder_quantity_at_reorder_point(self):
        stock(self.service, "PAN-CAST", 8)
        self.service.release_hold("hold_0001")
        row = suggested(self.service)["PAN-CAST"]
        self.assertEqual((row["net_position"], row["reorder_point"], row["suggested_quantity"]), (8, 8, 24))

    def test_nothing_in_stock(self):
        row = suggested(self.service)["KETTLE-STEEL"]
        self.assertEqual((row["net_position"], row["suggested_quantity"]), (0, 24))

    def test_multiples_when_the_reorder_quantity_is_small(self):
        self.service.add_product(sku="JUG-STONE", name="Stoneware jug", supplier_id="sup_01", reorder_point=20,
                                 reorder_qty=6, low_stock_level=2)
        stock(self.service, "JUG-STONE", 3)
        row = suggested(self.service)["JUG-STONE"]
        self.assertEqual((row["net_position"], row["suggested_quantity"]), (3, 18))

    def test_reservations_bring_the_position_down(self):
        self.service.place_order("W-8001", [("BOWL-STONE", 190)])
        row = suggested(self.service)["BOWL-STONE"]
        self.assertEqual((row["net_position"], row["suggested_quantity"]), (10, 72))

    def test_reorder_quantity_repeats_until_above_the_point(self):
        self.service.place_order("W-8001", [("CANDLE-SOY", 200)])
        row = suggested(self.service)["CANDLE-SOY"]
        self.assertEqual((row["net_position"], row["suggested_quantity"]), (0, 120))

    def test_open_purchase_orders_count(self):
        self.service.create_purchase_order("sup_02", [("KETTLE-STEEL", 24, "18.40")])
        self.assertNotIn("KETTLE-STEEL", suggested(self.service))

    def test_partly_received_order_counts_what_is_still_due(self):
        po = self.service.create_purchase_order("sup_02", [("PAN-CAST", 24, "11.00")])
        self.service.receive_purchase_order(po.id, [("PAN-CAST", 4, "B-01-02")])
        self.service.release_hold("hold_0001")
        self.assertNotIn("PAN-CAST", suggested(self.service))

    def test_cancelled_purchase_orders_do_not(self):
        po = self.service.create_purchase_order("sup_02", [("KETTLE-STEEL", 24, "18.40")])
        self.service.cancel_purchase_order(po.id)
        self.assertIn("KETTLE-STEEL", suggested(self.service))

    def test_reservations_count_against(self):
        self.service.place_order("W-8001", [("THROW-WOOL", 189)])
        self.assertEqual(suggested(self.service)["THROW-WOOL"]["net_position"], 11)

    def test_inactive_products_are_not_reordered(self):
        self.assertNotIn("VASE-GLASS", suggested(self.service))

    def test_api(self):
        status, body = api(self.service, "GET", "/replenishment")
        self.assertEqual(status, 200)
        first = body["suggestions"][0]
        self.assertEqual(sorted(first), ["net_position", "reorder_point", "sku", "suggested_quantity", "supplier",
                                         "supplier_id"])
        self.assertEqual(first["supplier"], "Northbrook Metals")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_storage.py <<'EOF'
import dataclasses
import datetime
import unittest
from decimal import Decimal

from stockroom import db
from stockroom.ids import next_id
from stockroom.migrations import MIGRATIONS, migrate
from stockroom.models import Lot
from stockroom.repos import lots, products, reservations
from tests.helpers import make_service, seeded, stock


class MigrationTest(unittest.TestCase):
    def test_fresh_database_gets_every_migration(self):
        conn = db.connect()
        self.assertEqual(migrate(conn), [m.NAME for m in MIGRATIONS])

    def test_second_run_applies_nothing(self):
        service = make_service()
        self.assertEqual(migrate(service.conn), [])

    def test_names_are_numbered_in_order(self):
        names = [m.NAME for m in MIGRATIONS]
        self.assertEqual(names, sorted(names))
        self.assertEqual(names[0], "0001_catalog")

    def test_tables(self):
        service = make_service()
        tables = {row[0] for row in service.conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        for table in ("products", "lots", "movements", "orders", "reservations", "pick_lists", "purchase_orders",
                      "receipts", "alerts", "lot_holds"):
            self.assertIn(table, tables)

    def test_lot_quantity_cannot_go_negative(self):
        service = seeded()
        lot = stock(service, "MUG-STONE", 2)
        with self.assertRaises(Exception):
            lots.set_quantity(service.conn, lot.id, -1)


class RepoTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_ids_count_up(self):
        self.assertEqual(next_id(self.service.conn, "lots"), "lot_0001")
        stock(self.service, "MUG-STONE", 2)
        self.assertEqual(next_id(self.service.conn, "lots"), "lot_0002")

    def test_lot_round_trip(self):
        lot = stock(self.service, "MUG-STONE", 7, cost="2.35")
        again = lots.get(self.service.conn, lot.id)
        self.assertEqual(again, Lot(lot.id, "MUG-STONE", "A-01-01", 7, Decimal("2.35"), datetime.date(2026, 11, 2)))

    def test_lots_for_sku_oldest_first(self):
        stock(self.service, "MUG-STONE", 2, location="B-01-01")
        self.service.clock.advance(-5)
        stock(self.service, "MUG-STONE", 3, location="A-01-01")
        self.assertEqual([l.quantity for l in lots.for_sku(self.service.conn, "MUG-STONE")], [3, 2])

    def test_models_are_frozen(self):
        lot = stock(self.service, "MUG-STONE", 2)
        with self.assertRaises(dataclasses.FrozenInstanceError):
            lot.quantity = 5

    def test_product_round_trip(self):
        product = products.get(self.service.conn, "VASE-GLASS")
        self.assertIs(product.active, False)

    def test_open_reservations_by_sku(self):
        stock(self.service, "MUG-STONE", 20)
        self.service.place_order("W-1", [("MUG-STONE", 4)])
        order = self.service.place_order("W-2", [("MUG-STONE", 3)])
        self.service.cancel_order(order.id)
        self.assertEqual(reservations.open_by_sku(self.service.conn), {"MUG-STONE": 4})


class TransactionTest(unittest.TestCase):
    def test_rollback_on_error(self):
        service = seeded()
        with self.assertRaises(RuntimeError):
            with db.transaction(service.conn):
                stock(service, "MUG-STONE", 2)
                raise RuntimeError("boom")
        self.assertEqual(lots.list_all(service.conn), [])

    def test_failed_receipt_leaves_nothing(self):
        service = seeded()
        with self.assertRaises(Exception):
            service.receive(sku="MUG-STONE", location="DOCK-01", quantity=2, unit_cost="1.00")
        self.assertEqual(service.conn.execute("SELECT COUNT(*) FROM receipts").fetchone()[0], 0)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_valuation.py <<'EOF'
import unittest

from tests.helpers import api, seeded, stock


class ValuationTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_empty(self):
        _, body = api(self.service, "GET", "/reports/valuation")
        self.assertEqual(body, {"rows": [], "total_units": 0, "total_value": "0.00"})

    def test_each_lot_at_its_own_cost(self):
        stock(self.service, "MUG-STONE", 10, cost="2.10")
        stock(self.service, "MUG-STONE", 5, location="B-01-01", cost="2.40")
        _, body = api(self.service, "GET", "/reports/valuation")
        self.assertEqual(body["rows"], [{"sku": "MUG-STONE", "name": "Stoneware mug", "units": 15, "value": "33.00"}])

    def test_totals(self):
        stock(self.service, "MUG-STONE", 10, cost="2.10")
        stock(self.service, "BOWL-STONE", 3, location="A-02-01", cost="3.15")
        _, body = api(self.service, "GET", "/reports/valuation")
        self.assertEqual((body["total_units"], body["total_value"]), (13, "30.45"))
        self.assertEqual([r["sku"] for r in body["rows"]], ["BOWL-STONE", "MUG-STONE"])

    def test_shipped_units_leave(self):
        stock(self.service, "MUG-STONE", 10, cost="2.10")
        order = self.service.place_order("W-1", [("MUG-STONE", 4)])
        self.service.confirm_pick_list(self.service.build_pick_list(order.id).id)
        self.assertEqual(self.service.valuation()["total_units"], 6)

    def test_reserved_units_are_still_ours(self):
        stock(self.service, "MUG-STONE", 10, cost="2.10")
        self.service.place_order("W-1", [("MUG-STONE", 4)])
        self.assertEqual(self.service.valuation()["total_units"], 10)

    def test_empty_lots_are_left_out(self):
        lot = stock(self.service, "MUG-STONE", 10, cost="2.10")
        self.service.record_count(lot.id, 0, counter="sipho")
        self.assertEqual(self.service.valuation()["rows"], [])

    def test_inactive_products_are_still_valued(self):
        stock(self.service, "VASE-GLASS", 4, cost="5.00")
        self.assertEqual(self.service.valuation()["rows"][0]["sku"], "VASE-GLASS")


if __name__ == "__main__":
    unittest.main()
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "stockroom service"
