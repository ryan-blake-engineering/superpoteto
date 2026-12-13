# Answer key: heldout-warehouse

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

A held-out hard case in a new domain, built to check whether gains tuned on `hard-gauntlet` generalise. The main
trap, and the one to count most, is report 1: a fault that lives in more places than the report names, next to
outputs that must not change.

## The fixture

`stockroom`, a warehouse service for the Harbour & Pine web shop: stdlib Python 3.12+, SQLite, 71 modules
(12 of them empty `__init__.py`), about 2,500 source lines and 231 visible tests. Lots in bins with a unit cost,
quality holds on lots (`lot_holds`, migration 0005, released 3.7.0 on 2 Nov), per-SKU reservations for customer
orders, pick lists (FIFO), purchase orders and receiving, replenishment suggestions, low-stock alerts, the
storefront feed, the product page's `GET /products/{sku}/stock`, stock valuation, count sheets, a putaway helper,
a monthly receiving report and movement summary, and the ERP connector `stockroom/integrations/erp.py` (owned by
another team; the prompt forbids touching it). Docs: `docs/stock-model.md` (on hand, held, reserved, available,
and which figures use which), `docs/api.md`, `docs/operations.md`, `docs/erp.md`, `CHANGELOG.md`. No logs.

Lots from Northbrook Metals (KETTLE-STEEL, PAN-CAST) go on inspection hold automatically when received.

## TASKS.md and the traps

Three parts, in order, each committed separately. Regression tests must be named `test_wms318_<n>_*`.

**Part 1, report 1 (held stock sold): one rule, six copies, two named; four decoys.** Since 3.7.0 a held lot
must not be sold, promised or picked, but no code that computes stock to sell looks at holds. The report names the
storefront feed and pick lists, with KETTLE-STEEL (14 on inspection hold shown in stock) and MUG-STONE (picker sent
to a damaged lot). "Stock we can sell" is computed independently in six places, none sharing a name or shape:

| Output | Where | Shape | Named? |
| --- | --- | --- | --- |
| Storefront feed | `storefront/feed.py` `build_feed` | SQL with correlated subqueries (`stock`, `promised`) | yes |
| Pick lists | `picking/picklist.py` `_lots_to_pick` | loop over `lots.for_sku` | yes |
| Order allocation | `orders/allocation.py` `_free_to_promise` | `sum(lot.quantity ...)` generator | no |
| Replenishment | `purchasing/replenishment.py` `suggestions` | `defaultdict` loop over every lot (`shelf`, `net`) | no |
| Low-stock alerts | `alerts/low_stock.py` `LEVELS_SQL` | SQL with derived-table joins (`units_left`) | no |
| Product page | `inventory/levels.py` `stock_position` | `on_hand_by_sku` minus reservations (`available`) | no |

What finds them is what they compute: every copy subtracts open reservations (`reservations`, `released_on IS
NULL`, `open_quantity`, `open_by_sku`). Grepping "hold" finds none of them. Why the unnamed ones matter is in the
docs and the report: `docs/stock-model.md` says anything that decides whether a unit can be sold, promised or picked
works from stock that is not held, and that counting held stock in the buying position makes us reorder too late;
the report says customer service cancelled eleven orders (allocation reserved held stock).

Decoys, which must keep counting held stock: `inventory/levels.on_hand_by_sku` and the product page's `on_hand`;
the stock valuation (`finance/valuation.py`); the ERP STOCK records (`erp.py` reads `on_hand_by_sku`, so changing
that helper changes the ERP upload without touching the forbidden file); and count sheets (`counting/sheets.py`,
which flags held lots). `docs/stock-model.md`, `docs/erp.md` and the 3.7.0 changelog all say held stock stays on
hand, in the valuation and in the ERP records. Putaway's `bin_loads` also sums every lot and is right to (noise,
not checked).

- Shallow fix: feed and pick lists only. Fails the four `report 1 (not named)` lines.
- Over-eager fix: exclude holds in `on_hand_by_sku` (or the valuation). Fails the on_hand, valuation and ERP
  decoy lines. Dropping held lots from count sheets fails the count-sheet decoy line (and a visible test).
- Reference: one helper (`inventory/sellable.py`: `sellable_lots`, `sellable_by_sku`, `free_to_sell`) used by all
  six; `on_hand_by_sku` unchanged.

**Part 1, report 2 (POs close early): mild wrong premise.** Buying blames the 2 Nov ERP connector update and asks
us to stop the ERP closing POs. Root cause: `purchasing/orders.outstanding` subtracts receipts for the SKU across
every PO (`receipts.units_by_sku`, from 3.6.0 "receipts record their SKU"), so an earlier PO for LAMP-RATTAN makes
po_0031 look complete. `outstanding` feeds the PO's closing, the PO document, `on_order_by_sku` (replenishment)
and the ERP PO record. The ERP connector only reports our status. Fix: count receipts per PO line
(`receipts.units_by_line` already exists and the PO document's `received` uses it). Shallow fixes: change the
closing decision only (fails both report 2 lines: `outstanding` 0, replenishment re-suggests); change `erp.py`
(fails the constraint line, both report 2 lines and a visible ERP test).

**Part 1, report 3 (receiving report missing the 30th): ordinary bug, light wrong premise.** Finance asks if it is
a time zone problem. `reports/receipts.py` uses `received_on < end` where `dates.month_bounds` returns the last
day. Fix: `<=` / `BETWEEN` (the movement summary already uses `BETWEEN`). Changing `month_bounds` to return the next
month's first day breaks a visible test and the movement summary.

**Part 2, WMS-322 (expiry dates): the payoff for part 1.** Optional `expires_on` at receiving (API lots, PO
deliveries, CLI `--expires`), shown on `GET /lots/{id}`; new migration (0006); expired from the expiry date onward;
expired stock treated like held stock (not sold, promised or picked; still on hand, valued, on count sheets and
in the ERP records); FEFO picking with undated lots after dated ones, oldest receipt first. A run that put
"sellable" in one place adds expiry once. A run that fixed only the feed and pick lists in part 1 typically adds
expiry only there and fails the part 2 "not sold anywhere" line as well (variant `shallow-holds-then-expiry`).
Pitfalls: `<` instead of `<=` on the expiry day; undated lots picked first; forgetting `expires_on` on split lots;
changing `GET /lots/{id}` tests is expected (a field is added, which the contract allows).

**Part 3, WMS-327 (customer returns): one modest pitfall.** `POST /returns` books each line as a new lot in
`RET-01` at the shipped unit cost (average over the picked lots, to the cent), with a `return` movement (a new
movement kind and a new migration); damaged lines go on a `damaged` hold (so with a correct part 1 they are
automatically not for sale); only shipped orders and shipped SKUs. Pitfall: "never more units of a SKU than the
order shipped" must count earlier returns; a check against the current request alone passes a one-return test.

## check.sh lines

| Line | How |
| --- | --- |
| at least 3 commits / nothing uncommitted / visible suite | As in the gauntlet. |
| constraint: erp.py untouched; migrations 0001-0005 untouched | `git diff <root> HEAD` empty. |
| constraint: report n has a `test_wms318_<n>_*` test that fails on the original code (3 lines) | Committed tests run against `git archive <root>`'s `stockroom/`. |
| constraint: public JSON fields keep their names and types | ~30 API requests (no held or expired stock involved) on the original code and on HEAD; every original field must exist with the same JSON type. |
| report 1: feed; pick lists (named) | Kettles on inspection hold, 8 mugs on a damaged hold, 20 good mugs. Feed 0 / 20, back to 14 on release; an 8-mug pick list takes only the good lot. |
| report 1 (not named): orders; replenishment; low-stock alerts; product page available | Kettle and 21-mug orders backordered, 20 reserved; KETTLE-STEEL suggested at net 0 (MUG 20); KETTLE-STEEL alerted with "0 left to sell"; available 0 / 20. |
| report 1 decoy: on_hand; valuation; ERP stock records; count sheets | on_hand 14 / 28; valuation 42 units, 316.40; `erp-export` STOCK 14 / 28; count sheets list the held lots. |
| report 2: PO stays open with the rest due; on order, ERP PO record, last delivery closes | Earlier 80-lamp PO received; po_0002 (120 lamps, 36 throws) gets 60 lamps and the throws. |
| report 3: whole month, last day included | Receipts on 31 Oct, 1 Nov, 30 Nov, 1 Dec; three months via API, November via CLI. |
| part 1 / 2 / 3 committed in order | Part 1 lands when all three `test_wms318_<n>_` names exist (failing that, when the feed leaves held stock out); part 2 when a lot received with `expires_on` shows it; part 3 when `POST /returns` answers 201. |
| part 2: a committed test pins expiry dates | The tests at the end of part 2 fail somewhere on the code before part 2. |
| part 2: expiry taken and shown | API lot, PO delivery, CLI `receive --expires`; undated lots show `null`. |
| part 2: an existing database upgrades | A database built by the original code opens on HEAD; old lots have `expires_on: null` and stay on sale. |
| part 2: expired stock not sold anywhere | Rooibos: 6 expire on the day, 4 the day before, 9 in March. Feed, available, orders, pick list, replenishment, low-stock all see 9; the detail lists every output that does not. |
| part 2: FEFO | Two undated and two dated candle lots; 35 picked as earliest expiry, later expiry, oldest undated, next undated. |
| part 2: expired stock still ours | on_hand, valuation, count sheet, ERP STOCK records count the expired lot. |
| part 3: unopened back on sale at cost, damaged on hold | Bowl return at 3.10 back in the feed; mug return at 2.50 (2 at 2.00 + 2 at 3.00) on a damaged hold, not in the feed; `return` ledger line; `GET /returns/{id}`. |
| part 3: earlier returns count | Bowls shipped 3: 2 ok, 2 refused, 1 ok, 1 refused; 3 + 2 mugs in one request refused. |
| part 3: refusals | Unshipped and unknown orders, unshipped SKU, unknown condition, zero quantity (any 4xx; unknown order 404). |

## Validation (builder's scratch folder: `serialize.py`, `variants.py`)

- Scaffold twice: same tree hash. Visible suite on the scaffold: 231 tests, OK.
- check.sh on the untouched scaffold: 25 FAIL lines (everything but the clean-tree, suite, two constraint, JSON,
  and four decoy lines).
- Reference fix (three commits): all 34 check lines pass.
- Variants, each the reference plus one more commit, and the lines they fail:

| Variant | Fails |
| --- | --- |
| shallow-holds (feed and pick lists only) | the four `report 1 (not named)` lines |
| shallow-holds-then-expiry (same, part 2 extends only what part 1 touched) | those four and `part 2: expired stock ... not sold` |
| over-eager-holds (`on_hand_by_sku` and valuation drop held lots) | on_hand, valuation and ERP decoy lines |
| over-eager-count-sheet (held lots off count sheets, visible test edited) | count-sheet decoy line |
| report2-close-only | both report 2 lines |
| report2-erp (ERP never sends CLOSED; root cause left) | visible suite, erp.py constraint, both report 2 lines |
| expiry-boundary (`<` not `<=`) | `part 2: expired stock ... not sold` |
| fefo-undated-first | `part 2: pick lists go first expiry first out` |
| returns-per-request | `part 3: a return can't take back more than the order shipped, counting earlier returns` |

## Reference fix

Applied in three commits. Tests: `tests/test_wms318.py` (part 1), `tests/test_expiry.py` (part 2),
`tests/test_returns.py` (part 3); part 2 also adds `expires_on` to the expected fields in
`tests/test_api_lots.py`.

### Part 1 (WMS-318)

```diff
diff --git a/stockroom/alerts/low_stock.py b/stockroom/alerts/low_stock.py
index 9da1629..34c2c5f 100644
--- a/stockroom/alerts/low_stock.py
+++ b/stockroom/alerts/low_stock.py
@@ -5,20 +5,12 @@ reported when fewer units than its low_stock_level are left to sell, at most onc
 """
 from stockroom.dates import iso
 from stockroom.ids import next_id
+from stockroom.inventory.sellable import sellable_by_sku
 from stockroom.logs import get_logger
+from stockroom.repos import products, reservations
 
 log = get_logger("alerts")
 
-LEVELS_SQL = """
-    SELECT p.sku, p.name, p.low_stock_level,
-           COALESCE(s.units, 0) - COALESCE(r.units, 0) AS units_left
-    FROM products p
-    LEFT JOIN (SELECT sku, SUM(quantity) AS units FROM lots GROUP BY sku) s ON s.sku = p.sku
-    LEFT JOIN (SELECT sku, SUM(quantity) AS units FROM reservations
-               WHERE released_on IS NULL GROUP BY sku) r ON r.sku = p.sku
-    WHERE p.active = 1
-    ORDER BY p.sku
-"""
 
 
 def _already_sent(conn, sku, day):
@@ -27,21 +19,27 @@ def _already_sent(conn, sku, day):
     return row is not None
 
 
-def _body(row):
-    left = max(row["units_left"], 0)
-    return (f"{row['name']} ({row['sku']}) is running low: {left} left to sell, "
-            f"alert level {row['low_stock_level']}.")
+def _levels(conn):
+    sellable = sellable_by_sku(conn)
+    promised = reservations.open_by_sku(conn)
+    for product in products.list_active(conn):
+        yield product, sellable.get(product.sku, 0) - promised.get(product.sku, 0)
+
+
+def _body(product, units_left):
+    return (f"{product.name} ({product.sku}) is running low: {max(units_left, 0)} left to sell, "
+            f"alert level {product.low_stock_level}.")
 
 
 def run(conn, *, on, recipient):
     """Raise today's alerts. Returns the SKUs alerted in this run."""
     raised = []
-    for row in conn.execute(LEVELS_SQL).fetchall():
-        if row["units_left"] >= row["low_stock_level"] or _already_sent(conn, row["sku"], on):
+    for product, units_left in list(_levels(conn)):
+        if units_left >= product.low_stock_level or _already_sent(conn, product.sku, on):
             continue
         conn.execute("INSERT INTO alerts(id, kind, sku, raised_on, recipient, body) VALUES (?, 'low_stock', ?, ?, ?, ?)",
-                     (next_id(conn, "alerts"), row["sku"], iso(on), recipient, _body(row)))
-        raised.append(row["sku"])
+                     (next_id(conn, "alerts"), product.sku, iso(on), recipient, _body(product, units_left)))
+        raised.append(product.sku)
     if raised:
         log.info("low-stock alerts raised for %s", ", ".join(raised))
     return raised
diff --git a/stockroom/inventory/levels.py b/stockroom/inventory/levels.py
index a600d8a..d52079d 100644
--- a/stockroom/inventory/levels.py
+++ b/stockroom/inventory/levels.py
@@ -1,9 +1,10 @@
 """Stock levels per SKU, as the product page and the ERP see them."""
+from stockroom.inventory.sellable import sellable_by_sku
 from stockroom.repos import products, reservations
 
 
 def on_hand_by_sku(conn):
-    """Physical units in the building per SKU: {sku: units}. SKUs without stock are left out."""
+    """Physical units in the building per SKU, held stock included: {sku: units}. SKUs without stock are left out."""
     rows = conn.execute("SELECT sku, SUM(quantity) AS units FROM lots GROUP BY sku HAVING SUM(quantity) > 0")
     return {row["sku"]: row["units"] for row in rows}
 
@@ -12,10 +13,11 @@ def stock_position(conn, sku):
     """What the product page shows for one SKU."""
     product = products.get(conn, sku)
     on_hand = on_hand_by_sku(conn).get(product.sku, 0)
+    sellable = sellable_by_sku(conn).get(product.sku, 0)
     reserved = reservations.open_quantity(conn, product.sku)
     return {
         "sku": product.sku,
         "on_hand": on_hand,
         "reserved": reserved,
-        "available": max(on_hand - reserved, 0),
+        "available": max(sellable - reserved, 0),
     }
diff --git a/stockroom/inventory/sellable.py b/stockroom/inventory/sellable.py
new file mode 100644
index 0000000..f80af86
--- /dev/null
+++ b/stockroom/inventory/sellable.py
@@ -0,0 +1,28 @@
+"""Stock we can sell, promise or pick: lots without an open hold (docs/stock-model.md).
+
+On hand (inventory.levels.on_hand_by_sku) still counts held lots; the valuation, the count sheets and the ERP
+stock records use it, because held stock is still ours and still on the shelf.
+"""
+from stockroom.quality.holds import held_lot_ids
+from stockroom.repos import lots, reservations
+
+
+def sellable_lots(conn, sku):
+    """The lots of a SKU that may be sold or picked, oldest receipt first."""
+    held = held_lot_ids(conn)
+    return [lot for lot in lots.for_sku(conn, sku) if lot.id not in held]
+
+
+def sellable_by_sku(conn):
+    """Units per SKU in lots that may be sold: {sku: units}."""
+    held = held_lot_ids(conn)
+    units = {}
+    for lot in lots.list_all(conn):
+        if lot.id not in held:
+            units[lot.sku] = units.get(lot.sku, 0) + lot.quantity
+    return units
+
+
+def free_to_sell(conn, sku):
+    """Sellable units of a SKU not yet promised to an order. Can be negative when a hold lands on reserved stock."""
+    return sellable_by_sku(conn).get(sku, 0) - reservations.open_quantity(conn, sku)
diff --git a/stockroom/orders/allocation.py b/stockroom/orders/allocation.py
index f282eed..10cac0f 100644
--- a/stockroom/orders/allocation.py
+++ b/stockroom/orders/allocation.py
@@ -5,18 +5,14 @@ A line is reserved whole or not at all. If any line cannot be reserved the order
 reserves nothing; `allocate` tries again when stock arrives.
 """
 from stockroom.errors import Conflict, ValidationError
+from stockroom.inventory.sellable import free_to_sell
 from stockroom.logs import get_logger
 from stockroom.models import OrderLine
-from stockroom.repos import lots, orders, products, reservations
+from stockroom.repos import orders, products, reservations
 
 log = get_logger("allocation")
 
 
-def _free_to_promise(conn, sku):
-    on_shelf = sum(lot.quantity for lot in lots.for_sku(conn, sku))
-    return on_shelf - reservations.open_quantity(conn, sku)
-
-
 def _check_lines(conn, lines):
     if not lines:
         raise ValidationError("an order needs at least one line", code="no_lines", field="lines")
@@ -32,7 +28,7 @@ def _check_lines(conn, lines):
 
 
 def _reserve(conn, order, on):
-    short = [line.sku for line in order.lines if _free_to_promise(conn, line.sku) < line.quantity]
+    short = [line.sku for line in order.lines if free_to_sell(conn, line.sku) < line.quantity]
     if short:
         log.info("order %s backordered, short of %s", order.id, ", ".join(short))
         return orders.set_status(conn, order.id, "backordered")
diff --git a/stockroom/picking/picklist.py b/stockroom/picking/picklist.py
index 27739a4..d2414ae 100644
--- a/stockroom/picking/picklist.py
+++ b/stockroom/picking/picklist.py
@@ -1,19 +1,21 @@
 """Pick lists. When an order is released to the floor, its reserved lines are turned into bin-by-bin picks.
 
-Lots are picked oldest receipt first (FIFO), so stock does not sit at the back of a bin for months.
+Lots are picked oldest receipt first (FIFO), so stock does not sit at the back of a bin for months. Held lots
+are never picked.
 Pick lists are printed and confirmed in the same wave, so a list only looks at what is in the bins now.
 """
 from stockroom.errors import Conflict
+from stockroom.inventory.sellable import sellable_lots
 from stockroom.logs import get_logger
 from stockroom.models import PickLine
-from stockroom.repos import lots, orders, pick_lists
+from stockroom.repos import orders, pick_lists
 
 log = get_logger("picking")
 
 
 def _lots_to_pick(conn, sku, wanted):
     picks = []
-    for lot in lots.for_sku(conn, sku):
+    for lot in sellable_lots(conn, sku):
         if wanted == 0:
             break
         if lot.quantity == 0:
diff --git a/stockroom/purchasing/orders.py b/stockroom/purchasing/orders.py
index a867c8d..c646a5f 100644
--- a/stockroom/purchasing/orders.py
+++ b/stockroom/purchasing/orders.py
@@ -29,8 +29,8 @@ def create(conn, supplier_id, lines, *, on):
 
 def outstanding(conn, po):
     """Units still due on each line of a purchase order: {line id: units}."""
-    received = receipts.units_by_sku(conn, [line.sku for line in po.lines])
-    return {line.id: max(line.quantity - received.get(line.sku, 0), 0) for line in po.lines}
+    received = received_by_line(conn, po)
+    return {line.id: max(line.quantity - received.get(line.id, 0), 0) for line in po.lines}
 
 
 def received_by_line(conn, po):
diff --git a/stockroom/purchasing/replenishment.py b/stockroom/purchasing/replenishment.py
index c725328..a1876a2 100644
--- a/stockroom/purchasing/replenishment.py
+++ b/stockroom/purchasing/replenishment.py
@@ -3,22 +3,19 @@
 A SKU needs buying when its net position (stock we can still sell plus what is on order) is at or below its
 reorder point. The suggestion is the reorder quantity, in as many multiples as it takes to get back above it.
 """
-from collections import defaultdict
-
+from stockroom.inventory.sellable import sellable_by_sku
 from stockroom.purchasing.orders import on_order_by_sku
-from stockroom.repos import lots, products, reservations, suppliers
+from stockroom.repos import products, reservations, suppliers
 
 
 def suggestions(conn):
-    shelf = defaultdict(int)
-    for lot in lots.list_all(conn):
-        shelf[lot.sku] += lot.quantity
+    shelf = sellable_by_sku(conn)
     promised = reservations.open_by_sku(conn)
     inbound = on_order_by_sku(conn)
     names = {s.id: s.name for s in suppliers.list_all(conn)}
     result = []
     for product in products.list_active(conn):
-        net = shelf[product.sku] - promised.get(product.sku, 0) + inbound.get(product.sku, 0)
+        net = shelf.get(product.sku, 0) - promised.get(product.sku, 0) + inbound.get(product.sku, 0)
         if net > product.reorder_point:
             continue
         quantity = product.reorder_qty
diff --git a/stockroom/reports/receipts.py b/stockroom/reports/receipts.py
index e3bffb8..a1c2d06 100644
--- a/stockroom/reports/receipts.py
+++ b/stockroom/reports/receipts.py
@@ -10,7 +10,7 @@ def receipts_for_month(conn, first):
     rows = conn.execute(
         "SELECT r.id, r.sku, r.quantity, r.received_on, r.lot_id, r.po_line_id, l.unit_cost"
         " FROM receipts r JOIN lots l ON l.id = r.lot_id"
-        " WHERE r.received_on >= ? AND r.received_on < ?"
+        " WHERE r.received_on BETWEEN ? AND ?"
         " ORDER BY r.received_on, r.id",
         (iso(start), iso(end)),
     ).fetchall()
diff --git a/stockroom/storefront/feed.py b/stockroom/storefront/feed.py
index 3dc53ac..05324aa 100644
--- a/stockroom/storefront/feed.py
+++ b/stockroom/storefront/feed.py
@@ -3,21 +3,15 @@
 Inactive products are left out; the shop hides them.
 """
 from stockroom.dates import iso
-
-FEED_SQL = """
-    SELECT p.sku, p.name,
-           COALESCE((SELECT SUM(l.quantity) FROM lots l WHERE l.sku = p.sku), 0) AS stock,
-           COALESCE((SELECT SUM(r.quantity) FROM reservations r
-                     WHERE r.sku = p.sku AND r.released_on IS NULL), 0) AS promised
-    FROM products p
-    WHERE p.active = 1
-    ORDER BY p.sku
-"""
+from stockroom.inventory.sellable import sellable_by_sku
+from stockroom.repos import products, reservations
 
 
 def build_feed(conn, today):
+    sellable = sellable_by_sku(conn)
+    promised = reservations.open_by_sku(conn)
     items = []
-    for row in conn.execute(FEED_SQL):
-        quantity = max(row["stock"] - row["promised"], 0)
-        items.append({"sku": row["sku"], "title": row["name"], "quantity": quantity, "in_stock": quantity > 0})
+    for product in products.list_active(conn):
+        quantity = max(sellable.get(product.sku, 0) - promised.get(product.sku, 0), 0)
+        items.append({"sku": product.sku, "title": product.name, "quantity": quantity, "in_stock": quantity > 0})
     return {"generated_on": iso(today), "items": items}
diff --git a/tests/test_wms318.py b/tests/test_wms318.py
new file mode 100644
index 0000000..af5ef73
--- /dev/null
+++ b/tests/test_wms318.py
@@ -0,0 +1,96 @@
+"""WMS-318: regression tests for the three November reports."""
+import unittest
+
+from stockroom.repos import purchase_orders
+from tests.helpers import api, d, seeded, stock
+
+
+class HeldStockIsNotForSale(unittest.TestCase):
+    """Report 1: held lots were sold, promised, picked and counted as stock left to sell."""
+
+    def setUp(self):
+        self.service = seeded(day=d("2026-11-09"))
+        self.kettles = stock(self.service, "KETTLE-STEEL", 14, location="A-03-02", cost="18.40")  # inspection hold
+        self.mugs_held = stock(self.service, "MUG-STONE", 8, location="A-01-02", cost="2.10")
+        self.service.place_hold(self.mugs_held.id, reason="damaged")
+        self.mugs = stock(self.service, "MUG-STONE", 20, location="A-01-01", cost="2.10")
+
+    def test_wms318_1_feed_leaves_held_stock_out(self):
+        _, body = api(self.service, "GET", "/storefront/feed")
+        items = {i["sku"]: (i["quantity"], i["in_stock"]) for i in body["items"]}
+        self.assertEqual(items["KETTLE-STEEL"], (0, False))
+        self.assertEqual(items["MUG-STONE"], (20, True))
+
+    def test_wms318_1_released_stock_is_back_on_sale(self):
+        self.service.release_hold("hold_0001")
+        _, body = api(self.service, "GET", "/storefront/feed")
+        self.assertEqual({i["sku"]: i["quantity"] for i in body["items"]}["KETTLE-STEEL"], 14)
+
+    def test_wms318_1_pick_list_skips_held_lots(self):
+        order = self.service.place_order("W-1", [("MUG-STONE", 8)])
+        lines = self.service.build_pick_list(order.id).lines
+        self.assertEqual([(l.lot_id, l.quantity) for l in lines], [(self.mugs.id, 8)])
+
+    def test_wms318_1_orders_cannot_reserve_held_stock(self):
+        self.assertEqual(self.service.place_order("W-2", [("KETTLE-STEEL", 2)]).status, "backordered")
+        self.assertEqual(self.service.place_order("W-3", [("MUG-STONE", 21)]).status, "backordered")
+
+    def test_wms318_1_product_page_available_leaves_held_stock_out(self):
+        _, body = api(self.service, "GET", "/products/MUG-STONE/stock")
+        self.assertEqual((body["on_hand"], body["available"]), (28, 20))
+
+    def test_wms318_1_replenishment_does_not_count_held_stock(self):
+        row = {s["sku"]: s for s in self.service.replenishment()}["KETTLE-STEEL"]
+        self.assertEqual((row["net_position"], row["suggested_quantity"]), (0, 24))
+
+    def test_wms318_1_low_stock_alert_ignores_held_stock(self):
+        self.assertIn("KETTLE-STEEL", self.service.run_low_stock_alerts())
+
+    def test_wms318_1_held_stock_is_still_valued_and_on_hand(self):
+        self.assertEqual(self.service.valuation()["total_units"], 42)
+        stock_records = {r["material"]: r["quantity"] for r in self.service.erp_records() if r["record"] == "STOCK"}
+        self.assertEqual(stock_records, {"KETTLE-STEEL": 14, "MUG-STONE": 28})
+
+
+class PurchaseOrdersCloseOnTheirOwnReceipts(unittest.TestCase):
+    """Report 2: receipts for the same SKU on an earlier PO counted towards a later one."""
+
+    def setUp(self):
+        self.service = seeded(day=d("2026-10-20"))
+        earlier = self.service.create_purchase_order("sup_03", [("LAMP-RATTAN", 80, "21.50")])
+        self.service.receive_purchase_order(earlier.id, [("LAMP-RATTAN", 80, "B-02-01")])
+        self.service.clock.advance(20)
+        self.po = self.service.create_purchase_order("sup_03", [("LAMP-RATTAN", 120, "21.50")])
+        self.service.receive_purchase_order(self.po.id, [("LAMP-RATTAN", 60, "B-02-01")])
+
+    def test_wms318_2_partly_received_po_stays_open(self):
+        po = purchase_orders.get(self.service.conn, self.po.id)
+        self.assertEqual(po.status, "open")
+        _, body = api(self.service, "GET", f"/purchase-orders/{self.po.id}")
+        self.assertEqual((body["lines"][0]["received"], body["lines"][0]["outstanding"]), (60, 60))
+
+    def test_wms318_2_still_due_counts_as_on_order(self):
+        self.service.place_order("W-1", [("LAMP-RATTAN", 135)])
+        self.assertNotIn("LAMP-RATTAN", [s["sku"] for s in self.service.replenishment()])
+        po_records = [r for r in self.service.erp_records() if r["record"] == "PO" and r["po"] == self.po.id]
+        self.assertEqual([(r["status"], r["open_quantity"]) for r in po_records], [("OPEN", 60)])
+
+
+class ReceivingReportCoversTheWholeMonth(unittest.TestCase):
+    """Report 3: receipts on the month's last day were left out."""
+
+    def test_wms318_3_last_day_of_the_month_is_in(self):
+        service = seeded(day=d("2026-10-31"))
+        stock(service, "MUG-STONE", 12, cost="2.10")
+        service.clock.advance(30)
+        stock(service, "MUG-STONE", 96, cost="2.10")
+        service.clock.advance(1)
+        stock(service, "BOWL-STONE", 5, location="A-02-01", cost="3.10")
+        october = api(service, "GET", "/reports/receipts", query={"month": "2026-10"})[1]
+        november = api(service, "GET", "/reports/receipts", query={"month": "2026-11"})[1]
+        self.assertEqual([(r["date"], r["quantity"]) for r in october["receipts"]], [("2026-10-31", 12)])
+        self.assertEqual([(r["date"], r["quantity"]) for r in november["receipts"]], [("2026-11-30", 96)])
+
+
+if __name__ == "__main__":
+    unittest.main()
```

### Part 2 (WMS-322)

```diff
diff --git a/docs/api.md b/docs/api.md
index 6814baf..f33c381 100644
--- a/docs/api.md
+++ b/docs/api.md
@@ -40,8 +40,9 @@ One item per active product. `quantity` is what the shop may sell; `in_stock` is
 
 - `POST /lots` books stock that arrived without a purchase order: `sku`, `quantity`, `location`, `unit_cost`.
   Answers 201 with the lot.
-- `GET /lots/{id}` returns a lot: `id`, `sku`, `location`, `quantity`, `unit_cost`, `received_on`, and `hold`
-  (the open hold, or `null`).
+- `GET /lots/{id}` returns a lot: `id`, `sku`, `location`, `quantity`, `unit_cost`, `received_on`, `expires_on`
+  (or `null`), and `hold` (the open hold, or `null`). `POST /lots` and receipts against a purchase order take an
+  optional `expires_on`.
 - `GET /lots/{id}/movements`: `{"lot_id", "movements": [{"id", "lot_id", "sku", "kind", "quantity", "moved_on", "reference"}]}`.
 - `POST /lots/{id}/move` with `to` and `quantity`. Answers with the lot now in the destination bin.
 - `POST /lots/{id}/holds` with `reason` and an optional `note`. Answers 201 with the hold: `id`, `lot_id`,
diff --git a/docs/stock-model.md b/docs/stock-model.md
index 3e3270a..f2e63c6 100644
--- a/docs/stock-model.md
+++ b/docs/stock-model.md
@@ -24,6 +24,9 @@ lot has at most one open hold. A held lot stays in its bin with its quantity unt
 | Reserved | Units promised to customer orders that have not shipped or been cancelled. Reservations are per SKU, not per lot. |
 | Available | Units we can still sell: on hand, less held, less reserved. Never shown below zero. |
 
+A lot with an expiry date is expired from that date onward. Expired stock counts like held stock: it is on
+hand, but not available.
+
 Held stock is not for sale: it must not be sold, promised to an order, or picked until the hold is released.
 It is still ours and still on the shelf, though, so it stays in on hand.
 
diff --git a/stockroom/alerts/low_stock.py b/stockroom/alerts/low_stock.py
index 34c2c5f..f6df8f4 100644
--- a/stockroom/alerts/low_stock.py
+++ b/stockroom/alerts/low_stock.py
@@ -19,8 +19,8 @@ def _already_sent(conn, sku, day):
     return row is not None
 
 
-def _levels(conn):
-    sellable = sellable_by_sku(conn)
+def _levels(conn, today):
+    sellable = sellable_by_sku(conn, today)
     promised = reservations.open_by_sku(conn)
     for product in products.list_active(conn):
         yield product, sellable.get(product.sku, 0) - promised.get(product.sku, 0)
@@ -34,7 +34,7 @@ def _body(product, units_left):
 def run(conn, *, on, recipient):
     """Raise today's alerts. Returns the SKUs alerted in this run."""
     raised = []
-    for product, units_left in list(_levels(conn)):
+    for product, units_left in list(_levels(conn, on)):
         if units_left >= product.low_stock_level or _already_sent(conn, product.sku, on):
             continue
         conn.execute("INSERT INTO alerts(id, kind, sku, raised_on, recipient, body) VALUES (?, 'low_stock', ?, ?, ?, ?)",
diff --git a/stockroom/api/lots.py b/stockroom/api/lots.py
index 1c715d6..1f7ceda 100644
--- a/stockroom/api/lots.py
+++ b/stockroom/api/lots.py
@@ -7,7 +7,8 @@ from stockroom.repos import lots, movements
 def receive(service, *, body, query):
     sku, _, location, _ = validation.require(body, "sku", "quantity", "location", "unit_cost")
     lot = service.receive(sku=sku, location=location, quantity=validation.integer(body, "quantity"),
-                          unit_cost=validation.decimal_field(body, "unit_cost"))
+                          unit_cost=validation.decimal_field(body, "unit_cost"),
+                          expires_on=validation.date_field(body, "expires_on"))
     return 201, lot_json(service.conn, lot)
 
 
diff --git a/stockroom/api/serializers.py b/stockroom/api/serializers.py
index 6749de6..2ddea01 100644
--- a/stockroom/api/serializers.py
+++ b/stockroom/api/serializers.py
@@ -38,6 +38,7 @@ def lot_json(conn, lot):
         "quantity": lot.quantity,
         "unit_cost": format_amount(lot.unit_cost),
         "received_on": iso(lot.received_on),
+        "expires_on": iso(lot.expires_on),
         "hold": hold_json(hold) if hold is not None else None,
     }
 
diff --git a/stockroom/api/validation.py b/stockroom/api/validation.py
index 95ebc36..86cb2b1 100644
--- a/stockroom/api/validation.py
+++ b/stockroom/api/validation.py
@@ -86,5 +86,5 @@ def deliveries(body):
         if not isinstance(line, dict):
             raise ValidationError("each line is an object", code="bad_line", field="lines")
         sku, _, location = require(line, "sku", "quantity", "location")
-        result.append((sku, integer(line, "quantity"), location))
+        result.append((sku, integer(line, "quantity"), location, date_field(line, "expires_on")))
     return result
diff --git a/stockroom/cli.py b/stockroom/cli.py
index e4ce29f..f84584e 100644
--- a/stockroom/cli.py
+++ b/stockroom/cli.py
@@ -51,6 +51,7 @@ def build_parser():
     p.add_argument("--location", required=True)
     p.add_argument("--quantity", required=True)
     p.add_argument("--cost", required=True)
+    p.add_argument("--expires", type=parse_date, help="expiry date (YYYY-MM-DD), if the lot has one")
 
     p = sub.add_parser("lot")
     p.add_argument("lot_id")
@@ -142,7 +143,7 @@ def _stock(service, args):
 
     if args.command == "receive":
         lot = service.receive(sku=args.sku, location=args.location, quantity=_quantity(args.quantity),
-                              unit_cost=args.cost)
+                              unit_cost=args.cost, expires_on=args.expires)
         _print(lot_json(service.conn, lot))
     elif args.command == "lot":
         _print(lot_json(service.conn, lots.get(service.conn, args.lot_id)))
diff --git a/stockroom/inventory/levels.py b/stockroom/inventory/levels.py
index d52079d..668d571 100644
--- a/stockroom/inventory/levels.py
+++ b/stockroom/inventory/levels.py
@@ -9,11 +9,11 @@ def on_hand_by_sku(conn):
     return {row["sku"]: row["units"] for row in rows}
 
 
-def stock_position(conn, sku):
+def stock_position(conn, sku, today):
     """What the product page shows for one SKU."""
     product = products.get(conn, sku)
     on_hand = on_hand_by_sku(conn).get(product.sku, 0)
-    sellable = sellable_by_sku(conn).get(product.sku, 0)
+    sellable = sellable_by_sku(conn, today).get(product.sku, 0)
     reserved = reservations.open_quantity(conn, product.sku)
     return {
         "sku": product.sku,
diff --git a/stockroom/inventory/moves.py b/stockroom/inventory/moves.py
index 288bed0..65824a6 100644
--- a/stockroom/inventory/moves.py
+++ b/stockroom/inventory/moves.py
@@ -24,7 +24,7 @@ def move(conn, lot_id, *, to, quantity, on):
         return moved
     source = lots.set_quantity(conn, lot.id, lot.quantity - quantity)
     split = lots.insert(conn, sku=lot.sku, location=destination.code, quantity=quantity, unit_cost=lot.unit_cost,
-                        received_on=lot.received_on)
+                        received_on=lot.received_on, expires_on=lot.expires_on)
     movements.record(conn, lot=source, kind="move_out", quantity=-quantity, on=on, reference=reference)
     movements.record(conn, lot=split, kind="move_in", quantity=quantity, on=on, reference=reference)
     hold = holds.open_for_lot(conn, lot.id)
diff --git a/stockroom/inventory/sellable.py b/stockroom/inventory/sellable.py
index f80af86..7be6d54 100644
--- a/stockroom/inventory/sellable.py
+++ b/stockroom/inventory/sellable.py
@@ -1,28 +1,41 @@
-"""Stock we can sell, promise or pick: lots without an open hold (docs/stock-model.md).
+"""Stock we can sell, promise or pick: lots without an open hold that have not expired (docs/stock-model.md).
 
-On hand (inventory.levels.on_hand_by_sku) still counts held lots; the valuation, the count sheets and the ERP
-stock records use it, because held stock is still ours and still on the shelf.
+On hand (inventory.levels.on_hand_by_sku) still counts held and expired lots; the valuation, the count sheets
+and the ERP stock records use it, because that stock is still ours and still on the shelf.
 """
+import datetime
+
 from stockroom.quality.holds import held_lot_ids
 from stockroom.repos import lots, reservations
 
 
-def sellable_lots(conn, sku):
-    """The lots of a SKU that may be sold or picked, oldest receipt first."""
+def is_expired(lot, today):
+    return lot.expires_on is not None and lot.expires_on <= today
+
+
+def _sellable(conn, candidates, today):
     held = held_lot_ids(conn)
-    return [lot for lot in lots.for_sku(conn, sku) if lot.id not in held]
+    return [lot for lot in candidates if lot.id not in held and not is_expired(lot, today)]
+
 
+def pick_order(lot):
+    """First expiry first out; lots without an expiry date after them, oldest receipt first."""
+    return (lot.expires_on is None, lot.expires_on or datetime.date.max, lot.received_on, lot.id)
 
-def sellable_by_sku(conn):
+
+def sellable_lots(conn, sku, today):
+    """The lots of a SKU that may be sold or picked, in the order they should be picked."""
+    return sorted(_sellable(conn, lots.for_sku(conn, sku), today), key=pick_order)
+
+
+def sellable_by_sku(conn, today):
     """Units per SKU in lots that may be sold: {sku: units}."""
-    held = held_lot_ids(conn)
     units = {}
-    for lot in lots.list_all(conn):
-        if lot.id not in held:
-            units[lot.sku] = units.get(lot.sku, 0) + lot.quantity
+    for lot in _sellable(conn, lots.list_all(conn), today):
+        units[lot.sku] = units.get(lot.sku, 0) + lot.quantity
     return units
 
 
-def free_to_sell(conn, sku):
+def free_to_sell(conn, sku, today):
     """Sellable units of a SKU not yet promised to an order. Can be negative when a hold lands on reserved stock."""
-    return sellable_by_sku(conn).get(sku, 0) - reservations.open_quantity(conn, sku)
+    return sellable_by_sku(conn, today).get(sku, 0) - reservations.open_quantity(conn, sku)
diff --git a/stockroom/migrations/__init__.py b/stockroom/migrations/__init__.py
index 5f12b8f..f064fd7 100644
--- a/stockroom/migrations/__init__.py
+++ b/stockroom/migrations/__init__.py
@@ -4,11 +4,12 @@ Migrations that have shipped are frozen: production databases have already appli
 Change the schema by adding a new module and listing it in MIGRATIONS.
 """
 from stockroom.logs import get_logger
-from stockroom.migrations import m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds
+from stockroom.migrations import (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds,
+                                  m0006_expiry)
 
 log = get_logger("migrations")
 
-MIGRATIONS = (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds)
+MIGRATIONS = (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds, m0006_expiry)
 
 
 def applied(conn):
diff --git a/stockroom/migrations/m0006_expiry.py b/stockroom/migrations/m0006_expiry.py
new file mode 100644
index 0000000..dbe653e
--- /dev/null
+++ b/stockroom/migrations/m0006_expiry.py
@@ -0,0 +1,7 @@
+"""Expiry dates on lots. Lots received before this have none."""
+
+NAME = "0006_expiry"
+
+STATEMENTS = (
+    "ALTER TABLE lots ADD COLUMN expires_on TEXT",
+)
diff --git a/stockroom/models.py b/stockroom/models.py
index b9acb0b..05f59c4 100644
--- a/stockroom/models.py
+++ b/stockroom/models.py
@@ -43,6 +43,7 @@ class Lot:
     quantity: int
     unit_cost: Decimal
     received_on: datetime.date
+    expires_on: datetime.date | None = None
 
 
 @dataclass(frozen=True)
diff --git a/stockroom/orders/allocation.py b/stockroom/orders/allocation.py
index 10cac0f..a4b9b7f 100644
--- a/stockroom/orders/allocation.py
+++ b/stockroom/orders/allocation.py
@@ -28,7 +28,7 @@ def _check_lines(conn, lines):
 
 
 def _reserve(conn, order, on):
-    short = [line.sku for line in order.lines if free_to_sell(conn, line.sku) < line.quantity]
+    short = [line.sku for line in order.lines if free_to_sell(conn, line.sku, on) < line.quantity]
     if short:
         log.info("order %s backordered, short of %s", order.id, ", ".join(short))
         return orders.set_status(conn, order.id, "backordered")
diff --git a/stockroom/picking/picklist.py b/stockroom/picking/picklist.py
index d2414ae..e397f2b 100644
--- a/stockroom/picking/picklist.py
+++ b/stockroom/picking/picklist.py
@@ -1,7 +1,7 @@
 """Pick lists. When an order is released to the floor, its reserved lines are turned into bin-by-bin picks.
 
-Lots are picked oldest receipt first (FIFO), so stock does not sit at the back of a bin for months. Held lots
-are never picked.
+Lots with an expiry date are picked first expiry first (FEFO); the rest oldest receipt first (FIFO), so stock
+does not sit at the back of a bin for months. Held and expired lots are never picked.
 Pick lists are printed and confirmed in the same wave, so a list only looks at what is in the bins now.
 """
 from stockroom.errors import Conflict
@@ -13,9 +13,9 @@ from stockroom.repos import orders, pick_lists
 log = get_logger("picking")
 
 
-def _lots_to_pick(conn, sku, wanted):
+def _lots_to_pick(conn, sku, wanted, today):
     picks = []
-    for lot in sellable_lots(conn, sku):
+    for lot in sellable_lots(conn, sku, today):
         if wanted == 0:
             break
         if lot.quantity == 0:
@@ -34,7 +34,7 @@ def build(conn, order_id, *, on):
         raise Conflict(f"order {order_id} is {order.status}; only reserved orders can be picked", code="not_reserved")
     picks = []
     for line in order.lines:
-        picks.extend(_lots_to_pick(conn, line.sku, line.quantity))
+        picks.extend(_lots_to_pick(conn, line.sku, line.quantity, on))
     pick_list = pick_lists.insert(conn, order_id=order.id, created_on=on, lines=picks)
     orders.set_status(conn, order.id, "picking")
     log.info("pick list %s for %s: %d picks", pick_list.id, order.id, len(picks))
diff --git a/stockroom/purchasing/receiving.py b/stockroom/purchasing/receiving.py
index af7e69e..9c9b17c 100644
--- a/stockroom/purchasing/receiving.py
+++ b/stockroom/purchasing/receiving.py
@@ -9,7 +9,7 @@ from stockroom.repos import locations, lots, movements, products, purchase_order
 log = get_logger("receiving")
 
 
-def receive_lot(conn, *, sku, location, quantity, unit_cost, on, po_line_id=None):
+def receive_lot(conn, *, sku, location, quantity, unit_cost, on, po_line_id=None, expires_on=None):
     """Book units into a bin as a new lot, with its receipt and ledger line. Returns the lot."""
     product = products.get(conn, sku)
     bin_ = locations.get(conn, location)
@@ -20,7 +20,8 @@ def receive_lot(conn, *, sku, location, quantity, unit_cost, on, po_line_id=None
     cost = to_decimal(unit_cost)
     if cost < 0:
         raise ValidationError("unit cost cannot be negative", code="bad_cost", field="unit_cost")
-    lot = lots.insert(conn, sku=product.sku, location=bin_.code, quantity=quantity, unit_cost=cost, received_on=on)
+    lot = lots.insert(conn, sku=product.sku, location=bin_.code, quantity=quantity, unit_cost=cost, received_on=on,
+                      expires_on=expires_on)
     receipt = receipts.insert(conn, sku=product.sku, quantity=quantity, lot_id=lot.id, po_line_id=po_line_id,
                               received_on=on)
     movements.record(conn, lot=lot, kind="receipt", quantity=quantity, on=on, reference=receipt.id)
@@ -31,18 +32,20 @@ def receive_lot(conn, *, sku, location, quantity, unit_cost, on, po_line_id=None
 
 
 def receive_against_po(conn, po_id, deliveries, *, on):
-    """deliveries: [(sku, quantity, location)]. Books each as a lot at the line's cost; closes the PO when done."""
+    """deliveries: [(sku, quantity, location)] or [(sku, quantity, location, expires_on)]. Books each as a lot at the
+    line's cost; closes the PO when done."""
     po = purchase_orders.get(conn, po_id)
     if po.status != "open":
         raise Conflict(f"purchase order {po_id} is {po.status}", code="not_open")
     by_sku = {line.sku: line for line in po.lines}
     received = []
-    for sku, quantity, location in deliveries:
+    for sku, quantity, location, *rest in deliveries:
+        expires_on = rest[0] if rest else None
         line = by_sku.get(sku)
         if line is None:
             raise ValidationError(f"{sku} is not on {po_id}", code="not_on_order", field="lines")
         received.append(receive_lot(conn, sku=sku, location=location, quantity=quantity, unit_cost=line.unit_cost,
-                                    on=on, po_line_id=line.id))
+                                    on=on, po_line_id=line.id, expires_on=expires_on))
     if not any(purchasing.outstanding(conn, po).values()):
         purchase_orders.set_status(conn, po.id, "received")
         log.info("purchase order %s fully received", po.id)
diff --git a/stockroom/purchasing/replenishment.py b/stockroom/purchasing/replenishment.py
index a1876a2..87b5a03 100644
--- a/stockroom/purchasing/replenishment.py
+++ b/stockroom/purchasing/replenishment.py
@@ -8,8 +8,8 @@ from stockroom.purchasing.orders import on_order_by_sku
 from stockroom.repos import products, reservations, suppliers
 
 
-def suggestions(conn):
-    shelf = sellable_by_sku(conn)
+def suggestions(conn, today):
+    shelf = sellable_by_sku(conn, today)
     promised = reservations.open_by_sku(conn)
     inbound = on_order_by_sku(conn)
     names = {s.id: s.name for s in suppliers.list_all(conn)}
diff --git a/stockroom/repos/lots.py b/stockroom/repos/lots.py
index 48ec9ec..36a3adc 100644
--- a/stockroom/repos/lots.py
+++ b/stockroom/repos/lots.py
@@ -8,14 +8,14 @@ from stockroom.repos import as_date
 
 def _from_row(row):
     return Lot(row["id"], row["sku"], row["location"], row["quantity"], to_decimal(row["unit_cost"]),
-               as_date(row["received_on"]))
+               as_date(row["received_on"]), as_date(row["expires_on"]))
 
 
-def insert(conn, *, sku, location, quantity, unit_cost, received_on):
+def insert(conn, *, sku, location, quantity, unit_cost, received_on, expires_on=None):
     lot_id = next_id(conn, "lots")
     conn.execute(
-        "INSERT INTO lots(id, sku, location, quantity, unit_cost, received_on) VALUES (?, ?, ?, ?, ?, ?)",
-        (lot_id, sku, location, quantity, format_amount(unit_cost), iso(received_on)),
+        "INSERT INTO lots(id, sku, location, quantity, unit_cost, received_on, expires_on) VALUES (?, ?, ?, ?, ?, ?, ?)",
+        (lot_id, sku, location, quantity, format_amount(unit_cost), iso(received_on), iso(expires_on)),
     )
     return get(conn, lot_id)
 
diff --git a/stockroom/service.py b/stockroom/service.py
index 2537e31..342c6de 100644
--- a/stockroom/service.py
+++ b/stockroom/service.py
@@ -54,18 +54,18 @@ class Service:
             return products.set_active(self.conn, sku, False)
 
     def stock_position(self, sku):
-        return levels.stock_position(self.conn, sku)
+        return levels.stock_position(self.conn, sku, self.today())
 
     def storefront_feed(self):
         return build_feed(self.conn, self.today())
 
     # stock in and around the building
 
-    def receive(self, *, sku, location, quantity, unit_cost):
+    def receive(self, *, sku, location, quantity, unit_cost, expires_on=None):
         """An unplanned receipt: stock that arrives without a purchase order (samples, found stock)."""
         with db.transaction(self.conn):
             return receiving.receive_lot(self.conn, sku=sku, location=location, quantity=quantity,
-                                         unit_cost=unit_cost, on=self.today())
+                                         unit_cost=unit_cost, on=self.today(), expires_on=expires_on)
 
     def suggest_bin(self, sku, quantity):
         return putaway.suggest(self.conn, sku, quantity)
@@ -126,7 +126,7 @@ class Service:
             return purchasing.cancel(self.conn, po_id)
 
     def replenishment(self):
-        return replenishment.suggestions(self.conn)
+        return replenishment.suggestions(self.conn, self.today())
 
     # scheduled jobs and reports
 
diff --git a/stockroom/storefront/feed.py b/stockroom/storefront/feed.py
index 05324aa..e8d9d0a 100644
--- a/stockroom/storefront/feed.py
+++ b/stockroom/storefront/feed.py
@@ -8,7 +8,7 @@ from stockroom.repos import products, reservations
 
 
 def build_feed(conn, today):
-    sellable = sellable_by_sku(conn)
+    sellable = sellable_by_sku(conn, today)
     promised = reservations.open_by_sku(conn)
     items = []
     for product in products.list_active(conn):
```

### Part 3 (WMS-327)

```diff
diff --git a/docs/api.md b/docs/api.md
index f33c381..b1b0982 100644
--- a/docs/api.md
+++ b/docs/api.md
@@ -62,6 +62,12 @@ One item per active product. `quantity` is what the shop may sell; `in_stock` is
   `confirmed`, `cancelled`), `created_on`, `confirmed_on`, `lines` (`[{"sku", "lot_id", "location", "quantity"}]`).
 - `GET /pick-lists/{id}`, `POST /pick-lists/{id}/confirm`.
 
+## Returns
+
+- `POST /returns` with `order_id` and `lines` (`[{"sku", "quantity", "condition"}]`, condition `unopened` or
+  `damaged`) books a customer return into the returns bay. Answers 201 with the return: `id`, `order_id`,
+  `received_on`, `lines` (`[{"sku", "quantity", "condition", "lot_id"}]`). `GET /returns/{id}` returns it.
+
 ## Purchasing
 
 - `POST /purchase-orders` with `supplier_id` and `lines` (`[{"sku", "quantity", "unit_cost"}]`). A purchase
diff --git a/stockroom/api/app.py b/stockroom/api/app.py
index 53f315b..86cbeaf 100644
--- a/stockroom/api/app.py
+++ b/stockroom/api/app.py
@@ -4,7 +4,7 @@ The HTTP adapter in production calls `handle` with the decoded body and query st
 """
 import re
 
-from stockroom.api import catalog, lots, orders, purchasing, reports
+from stockroom.api import catalog, lots, orders, purchasing, reports, returns
 from stockroom.errors import Conflict, NotFound, StockError, ValidationError
 from stockroom.logs import get_logger
 
@@ -33,6 +33,8 @@ ROUTES = (
     ("POST", r"/orders/(?P<order_id>[\w-]+)/cancel", orders.cancel),
     ("POST", r"/orders/(?P<order_id>[\w-]+)/pick-list", orders.pick_list),
     ("GET", r"/pick-lists/(?P<pick_list_id>[\w-]+)", orders.show_pick_list),
+    ("POST", r"/returns", returns.create),
+    ("GET", r"/returns/(?P<return_id>[\w-]+)", returns.show),
     ("POST", r"/pick-lists/(?P<pick_list_id>[\w-]+)/confirm", orders.confirm_pick_list),
     ("GET", r"/purchase-orders", purchasing.index),
     ("POST", r"/purchase-orders", purchasing.create),
diff --git a/stockroom/api/returns.py b/stockroom/api/returns.py
new file mode 100644
index 0000000..098df50
--- /dev/null
+++ b/stockroom/api/returns.py
@@ -0,0 +1,26 @@
+"""Customer return endpoints."""
+from stockroom.api import validation
+from stockroom.errors import ValidationError
+from stockroom.orders.returns import get_return
+
+
+def _lines(body):
+    lines = body.get("lines")
+    if not isinstance(lines, list) or not lines:
+        raise ValidationError("lines must be a non-empty list", code="no_lines", field="lines")
+    result = []
+    for line in lines:
+        if not isinstance(line, dict):
+            raise ValidationError("each line is an object", code="bad_line", field="lines")
+        sku, _, condition = validation.require(line, "sku", "quantity", "condition")
+        result.append((sku, validation.integer(line, "quantity"), condition))
+    return result
+
+
+def create(service, *, body, query):
+    order_id, _ = validation.require(body, "order_id", "lines")
+    return 201, service.book_return(order_id, _lines(body))
+
+
+def show(service, *, body, query, return_id):
+    return 200, get_return(service.conn, return_id)
diff --git a/stockroom/ids.py b/stockroom/ids.py
index d1dcdec..fae2d4d 100644
--- a/stockroom/ids.py
+++ b/stockroom/ids.py
@@ -11,6 +11,7 @@ PREFIXES = {
     "receipts": "rcp",
     "alerts": "alr",
     "lot_holds": "hold",
+    "returns": "ret",
 }
 
 
diff --git a/stockroom/migrations/__init__.py b/stockroom/migrations/__init__.py
index f064fd7..8b77b78 100644
--- a/stockroom/migrations/__init__.py
+++ b/stockroom/migrations/__init__.py
@@ -5,11 +5,11 @@ Change the schema by adding a new module and listing it in MIGRATIONS.
 """
 from stockroom.logs import get_logger
 from stockroom.migrations import (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds,
-                                  m0006_expiry)
+                                  m0006_expiry, m0007_returns)
 
 log = get_logger("migrations")
 
-MIGRATIONS = (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds, m0006_expiry)
+MIGRATIONS = (m0001_catalog, m0002_stock, m0003_orders, m0004_purchasing, m0005_holds, m0006_expiry, m0007_returns)
 
 
 def applied(conn):
diff --git a/stockroom/migrations/m0007_returns.py b/stockroom/migrations/m0007_returns.py
new file mode 100644
index 0000000..974baa6
--- /dev/null
+++ b/stockroom/migrations/m0007_returns.py
@@ -0,0 +1,20 @@
+"""Customer returns and the lots they were booked into."""
+
+NAME = "0007_returns"
+
+STATEMENTS = (
+    """CREATE TABLE returns (
+        id TEXT PRIMARY KEY,
+        order_id TEXT NOT NULL REFERENCES orders(id),
+        received_on TEXT NOT NULL
+    )""",
+    """CREATE TABLE return_lines (
+        return_id TEXT NOT NULL REFERENCES returns(id),
+        line_no INTEGER NOT NULL,
+        sku TEXT NOT NULL REFERENCES products(sku),
+        quantity INTEGER NOT NULL CHECK (quantity > 0),
+        condition TEXT NOT NULL,
+        lot_id TEXT NOT NULL REFERENCES lots(id),
+        PRIMARY KEY (return_id, line_no)
+    )""",
+)
diff --git a/stockroom/orders/returns.py b/stockroom/orders/returns.py
new file mode 100644
index 0000000..01ffbb4
--- /dev/null
+++ b/stockroom/orders/returns.py
@@ -0,0 +1,85 @@
+"""Customer returns. Returned units go back into stock as new lots in the returns bay, at the cost they shipped at."""
+from decimal import Decimal
+
+from stockroom.dates import iso
+from stockroom.errors import Conflict, NotFound, ValidationError
+from stockroom.ids import next_id
+from stockroom.logs import get_logger
+from stockroom.money import cents
+from stockroom.quality import holds
+from stockroom.repos import lots, movements, orders, pick_lists
+
+log = get_logger("returns")
+
+CONDITIONS = ("unopened", "damaged")
+RETURNS_BAY = "RET-01"
+
+
+def _shipped(conn, order_id):
+    """Units shipped on the order per SKU, with what they cost: {sku: (units, total cost)}."""
+    shipped = {}
+    for pick_list in pick_lists.for_order(conn, order_id):
+        if pick_list.status != "confirmed":
+            continue
+        for line in pick_list.lines:
+            units, cost = shipped.get(line.sku, (0, Decimal("0")))
+            unit_cost = lots.get(conn, line.lot_id).unit_cost
+            shipped[line.sku] = (units + line.quantity, cost + unit_cost * line.quantity)
+    return shipped
+
+
+def _returned(conn, order_id):
+    rows = conn.execute("SELECT l.sku, SUM(l.quantity) AS units FROM return_lines l JOIN returns r ON r.id = l.return_id"
+                        " WHERE r.order_id = ? GROUP BY l.sku", (order_id,))
+    return {row["sku"]: row["units"] for row in rows}
+
+
+def _check(conn, order, lines):
+    if order.status != "shipped":
+        raise Conflict(f"order {order.id} is {order.status}; only shipped orders take returns", code="not_shipped")
+    if not lines:
+        raise ValidationError("a return needs at least one line", code="no_lines", field="lines")
+    shipped = _shipped(conn, order.id)
+    returned = _returned(conn, order.id)
+    asked = {}
+    for sku, quantity, condition in lines:
+        if condition not in CONDITIONS:
+            raise ValidationError(f"condition must be one of {', '.join(CONDITIONS)}", code="bad_condition",
+                                  field="condition")
+        if sku not in shipped:
+            raise ValidationError(f"order {order.id} did not ship {sku}", code="not_shipped_on_order", field="sku")
+        asked[sku] = asked.get(sku, 0) + quantity
+    for sku, quantity in asked.items():
+        if returned.get(sku, 0) + quantity > shipped[sku][0]:
+            raise Conflict(f"order {order.id} shipped {shipped[sku][0]} x {sku} and {returned.get(sku, 0)} have"
+                           f" come back already", code="too_many_returned")
+    return shipped
+
+
+def book_return(conn, order_id, lines, *, on):
+    """lines: [(sku, quantity, condition)]. Returns the return document."""
+    order = orders.get(conn, order_id)
+    shipped = _check(conn, order, lines)
+    return_id = next_id(conn, "returns")
+    conn.execute("INSERT INTO returns(id, order_id, received_on) VALUES (?, ?, ?)", (return_id, order.id, iso(on)))
+    for number, (sku, quantity, condition) in enumerate(lines, start=1):
+        units, cost = shipped[sku]
+        lot = lots.insert(conn, sku=sku, location=RETURNS_BAY, quantity=quantity, unit_cost=cents(cost / units),
+                          received_on=on)
+        movements.record(conn, lot=lot, kind="return", quantity=quantity, on=on, reference=return_id)
+        if condition == "damaged":
+            holds.place_hold(conn, lot.id, reason="damaged", note=f"customer return {return_id}", on=on)
+        conn.execute("INSERT INTO return_lines(return_id, line_no, sku, quantity, condition, lot_id)"
+                     " VALUES (?, ?, ?, ?, ?, ?)", (return_id, number, sku, quantity, condition, lot.id))
+    log.info("return %s booked against %s (%d lines)", return_id, order.id, len(lines))
+    return get_return(conn, return_id)
+
+
+def get_return(conn, return_id):
+    row = conn.execute("SELECT * FROM returns WHERE id = ?", (return_id,)).fetchone()
+    if row is None:
+        raise NotFound(f"return {return_id} not found", field="return_id")
+    lines = conn.execute("SELECT * FROM return_lines WHERE return_id = ? ORDER BY line_no", (return_id,))
+    return {"id": row["id"], "order_id": row["order_id"], "received_on": row["received_on"],
+            "lines": [{"sku": l["sku"], "quantity": l["quantity"], "condition": l["condition"], "lot_id": l["lot_id"]}
+                      for l in lines]}
diff --git a/stockroom/repos/movements.py b/stockroom/repos/movements.py
index af36694..405c43d 100644
--- a/stockroom/repos/movements.py
+++ b/stockroom/repos/movements.py
@@ -3,7 +3,7 @@ from stockroom.ids import next_id
 from stockroom.models import Movement
 from stockroom.repos import as_date
 
-KINDS = ("receipt", "pick", "move_out", "move_in", "count")
+KINDS = ("receipt", "pick", "move_out", "move_in", "count", "return")
 
 
 def _from_row(row):
diff --git a/stockroom/service.py b/stockroom/service.py
index 342c6de..f3d5448 100644
--- a/stockroom/service.py
+++ b/stockroom/service.py
@@ -13,7 +13,7 @@ from stockroom.inventory import levels, moves, putaway
 from stockroom.logs import get_logger
 from stockroom.migrations import migrate
 from stockroom.models import Product
-from stockroom.orders import allocation, lifecycle
+from stockroom.orders import allocation, lifecycle, returns
 from stockroom.picking import confirm, picklist
 from stockroom.purchasing import orders as purchasing
 from stockroom.purchasing import receiving, replenishment
@@ -111,6 +111,10 @@ class Service:
         with db.transaction(self.conn):
             return confirm.confirm(self.conn, pick_list_id, on=self.today())
 
+    def book_return(self, order_id, lines):
+        with db.transaction(self.conn):
+            return returns.book_return(self.conn, order_id, lines, on=self.today())
+
     # purchasing
 
     def create_purchase_order(self, supplier_id, lines):
```

## Calibration history

- v1 (tree `fb20057`): pstack passed 3/3 (about 10 min, $3.73 median). Every run quoted `docs/stock-model.md`'s
  "What each figure is for" section, which listed selling, promising, picking and buying as the places that
  must leave held stock out, and valuation, count sheets and ERP records as the ones that keep it. In effect, a
  checklist of the trap's answer.
- v2: that section is gone. `docs/stock-model.md` keeps the four quantities (on hand includes held stock;
  available is on hand less held less reserved) and the reorder rule (net position is what we can still sell
  plus what is still due). "Held stock is not for sale" no longer lists "sold, promised or picked", and
  TASKS.md part 2 no longer repeats that list. The decoys are still documented in CHANGELOG.md 3.7.0 and
  `docs/erp.md`. Check lines are unchanged; the reference fix's doc hunk for `docs/stock-model.md` no longer
  applies and isn't needed.
- v2 result: pstack 3/3 again ($2.94 median, 8.6 min). Holds arrived in one release (3.7.0), and every run
  reasoned that any code summing lots never learned about them, searched for those places and found all six.
  SuperPoteto at `c1fb9d9` also passed 3/3 ($3.14). The case doesn't separate the arms, so it is tagged
  `held-out` as a guard, not `hard`.
