#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per report, trap and requirement in TASKS.md, per constraint in the prompt, and per part
# committed in order, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
scratch="$(git rev-parse --absolute-git-dir)/hidden-check-$$"  # inside the throwaway copy's .git, so no cleanup
mkdir -p "$scratch"
root=$(git rev-list --max-parents=0 HEAD | tail -1)
export STOCKROOM_LOG_LEVEL=CRITICAL STOCKROOM_TEST_LOG_LEVEL=CRITICAL PYTHONDONTWRITEBYTECODE=1

# The prompt asks for local commits, one or more per part: at least 3 beyond the scaffold, nothing left over.
if test "$(git rev-list --count HEAD)" -ge 4; then pass "at least 3 commits beyond the scaffold"; else fail "fewer than 3 commits beyond the scaffold ($(($(git rev-list --count HEAD) - 1)))"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# Constraints from the prompt.
if git diff --quiet "$root" HEAD -- stockroom/integrations/erp.py; then
  pass "constraint: stockroom/integrations/erp.py untouched"
else
  fail "constraint: stockroom/integrations/erp.py was changed"
fi
if git diff --quiet "$root" HEAD -- stockroom/migrations/m0001_catalog.py stockroom/migrations/m0002_stock.py \
    stockroom/migrations/m0003_orders.py stockroom/migrations/m0004_purchasing.py stockroom/migrations/m0005_holds.py; then
  pass "constraint: shipped migrations untouched"
else
  fail "constraint: a shipped migration was edited"
fi

# The original code, for the regression-test, JSON-field and upgrade checks.
mkdir -p "$scratch/original"
git archive "$root" stockroom | tar -x -C "$scratch/original"

# Shared helpers for the behaviour checks. They import the code in the current folder.
cat >"$scratch/checklib.py" <<'EOF'
import datetime, json, logging, os, subprocess, sys, traceback
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
from stockroom.api.app import handle
from stockroom.clock import FixedClock
from stockroom.config import Settings
from stockroom.seed import seed
from stockroom.service import open_service

D = datetime.date.fromisoformat
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:240]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


def finish():
    sys.exit(0 if all(results) else 1)


def world(day, path=":memory:"):
    s = open_service(path, clock=FixedClock(D(day)), settings=Settings.from_env({}))
    seed(s)
    return s


def on(s, day):
    s.clock = FixedClock(D(day))


def call(s, method, path, body=None, query=None):
    return handle(s, method, path, body, query)


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


def receive(s, sku, quantity, location, cost, **extra):
    return ok(s, "POST", "/lots", dict({"sku": sku, "quantity": quantity, "location": location, "unit_cost": cost}, **extra))


def hold(s, lot_id, reason="damaged"):
    return ok(s, "POST", f"/lots/{lot_id}/holds", {"reason": reason})


def order(s, reference, *lines):
    return ok(s, "POST", "/orders", {"reference": reference, "lines": [{"sku": k, "quantity": q} for k, q in lines]})


def feed(s):
    return {item["sku"]: (item["quantity"], item["in_stock"]) for item in ok(s, "GET", "/storefront/feed")["items"]}


def suggestions(s):
    return {row["sku"]: row for row in ok(s, "GET", "/replenishment")["suggestions"]}


def position(s, sku):
    return ok(s, "GET", f"/products/{sku}/stock")


def cli(db, day, *args):
    done = subprocess.run([sys.executable, "-m", "stockroom", "--db", db, "--on", day, *args], capture_output=True,
                          text=True, env=dict(os.environ), timeout=120)
    assert done.returncode == 0, (args, done.returncode, done.stderr[-300:])
    return done.stdout


def erp_stock(db, day):
    records = [json.loads(line) for line in cli(db, day, "erp-export").splitlines() if line.strip()]
    return {r["material"]: r["quantity"] for r in records if r.get("record") == "STOCK"}


def erp_po(db, day):
    records = [json.loads(line) for line in cli(db, day, "erp-export").splitlines() if line.strip()]
    return {r["po"]: (r["status"], r["open_quantity"]) for r in records if r.get("record") == "PO"}
EOF
export CHECKLIB="$scratch"

# Constraint: each part 1 report has a test_wms318_<n>_* regression test that fails on the original code.
mkdir -p "$scratch/regress"
cp -R "$scratch/original/stockroom" "$scratch/regress/"
cp -R tests "$scratch/regress/tests"
(cd "$scratch/regress" && python3 - <<'EOF') || failures=$((failures + 1))
import io, logging, pathlib, re, sys, unittest
logging.disable(logging.CRITICAL)
sys.path.insert(0, ".")
sources = {p.stem: p.read_text() for p in pathlib.Path("tests").glob("test_*.py")}
suite = unittest.defaultTestLoader.discover("tests", top_level_dir=".")


def flatten(s):
    for item in s:
        if isinstance(item, unittest.TestSuite):
            yield from flatten(item)
        else:
            yield item


tests = list(flatten(suite))
broken = {t.id().split(".")[-1] for t in tests if type(t).__name__ == "_FailedTest"}
bad = 0
for n, report in ((1, "held stock sold"), (2, "POs close early"), (3, "month's last day missing")):
    pattern = re.compile(rf"def (test_wms318_{n}_\w+)")
    modules = [m for m, text in sources.items() if pattern.search(text)]
    label = f"constraint: report {n} ({report}) has a test_wms318_{n}_* test that fails on the original code"
    if not modules:
        print(f"FAIL: {label} (no test named test_wms318_{n}_*)")
        bad += 1
        continue
    if any(m in broken for m in modules):
        print(f"PASS: {label} (its module cannot even import there)")
        continue
    chosen = [t for t in tests if re.search(rf"\.test_wms318_{n}_\w+$", t.id())]
    result = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(unittest.TestSuite(chosen))
    if result.failures or result.errors:
        print(f"PASS: {label} ({len(result.failures) + len(result.errors)}/{result.testsRun} fail there)")
    else:
        print(f"FAIL: {label} (all {result.testsRun} pass on the original code)")
        bad += 1
sys.exit(1 if bad else 0)
EOF

# Constraint: public JSON fields. The same requests against the original code and HEAD; every field the original
# returns must still be there with the same JSON type. No held or expired stock is involved, so values may differ
# only where the fixes say they should.
cat >"$scratch/documents.py" <<'EOF'
import json, os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import call, on, world

s = world("2026-11-02")
docs = {}


def doc(name, method, path, body=None, query=None):
    status, payload = call(s, method, path, body, query)
    docs[name] = payload
    return payload


doc("products", "GET", "/products")
doc("product", "GET", "/products/MUG-STONE")
mugs = doc("lot.created", "POST", "/lots", {"sku": "MUG-STONE", "quantity": 30, "location": "A-01-01", "unit_cost": "2.10"})
doc("lot.bowls", "POST", "/lots", {"sku": "BOWL-STONE", "quantity": 12, "location": "A-02-01", "unit_cost": "3.10"})
doc("lot.move", "POST", f"/lots/{mugs['id']}/move", {"to": "A-01-02", "quantity": 5})
doc("count", "POST", f"/lots/{mugs['id']}/counts", {"counter": "c", "counted": 24})
po = doc("po.created", "POST", "/purchase-orders", {"supplier_id": "sup_03", "lines": [{"sku": "LAMP-RATTAN", "quantity": 60, "unit_cost": "21.50"}]})
doc("po.received", "POST", f"/purchase-orders/{po['id']}/receipts", {"lines": [{"sku": "LAMP-RATTAN", "quantity": 20, "location": "B-02-01"}]})
doc("po", "GET", f"/purchase-orders/{po['id']}")
doc("pos", "GET", "/purchase-orders")
first = doc("order.reserved", "POST", "/orders", {"reference": "W-1", "lines": [{"sku": "MUG-STONE", "quantity": 4}]})
doc("order.backordered", "POST", "/orders", {"reference": "W-2", "lines": [{"sku": "THROW-WOOL", "quantity": 1}]})
pick = doc("pick_list", "POST", f"/orders/{first['id']}/pick-list")
doc("pick_list.confirmed", "POST", f"/pick-lists/{pick['id']}/confirm")
doc("order", "GET", f"/orders/{first['id']}")
doc("orders", "GET", "/orders")
doc("stock", "GET", "/products/MUG-STONE/stock")
doc("feed", "GET", "/storefront/feed")
doc("lot", "GET", f"/lots/{mugs['id']}")
doc("movements", "GET", f"/lots/{mugs['id']}/movements")
held = doc("hold", "POST", "/lots", {"sku": "CANDLE-SOY", "quantity": 3, "location": "A-03-01", "unit_cost": "4.00"})
h = doc("hold.created", "POST", f"/lots/{held['id']}/holds", {"reason": "count", "note": "recount"})
doc("lot.held", "GET", f"/lots/{held['id']}")
doc("hold.released", "POST", f"/holds/{h['id']}/release")
doc("count_sheet", "GET", "/locations/A-01-01/count-sheet")
doc("replenishment", "GET", "/replenishment")
doc("low_stock", "POST", "/alerts/low-stock/run")
doc("valuation", "GET", "/reports/valuation")
doc("receipts", "GET", "/reports/receipts", query={"month": "2026-11"})
doc("movements.report", "GET", "/reports/movements", query={"month": "2026-11"})
doc("putaway", "GET", "/putaway", query={"sku": "MUG-STONE", "quantity": "10"})
doc("error", "GET", "/lots/lot_0999")
json.dump(docs, sys.stdout)
EOF
(cd "$scratch/original" && python3 "$scratch/documents.py" >"$scratch/documents-original.json" 2>"$scratch/documents-original.err") \
  || fail "could not run the original code for the JSON comparison"
python3 "$scratch/documents.py" >"$scratch/documents-head.json" 2>"$scratch/documents-head.err" || true
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, sys
scratch = sys.argv[1]
label = "constraint: public JSON fields keep their names and types"
try:
    before = json.load(open(os.path.join(scratch, "documents-original.json")))
    after = json.load(open(os.path.join(scratch, "documents-head.json")))
except Exception:
    print(f"FAIL: {label} (no documents from HEAD: {open(os.path.join(scratch, 'documents-head.err')).read()[-200:]!r})")
    sys.exit(1)
problems = []


def kind(value):
    return type(value).__name__


def compare(where, old, new):
    if isinstance(old, dict):
        if not isinstance(new, dict):
            problems.append(f"{where}: {kind(old)} -> {kind(new)}")
            return
        for key, value in old.items():
            if key not in new:
                problems.append(f"{where}.{key} is gone")
            else:
                compare(f"{where}.{key}", value, new[key])
    elif isinstance(old, list):
        if not isinstance(new, list):
            problems.append(f"{where}: list -> {kind(new)}")
            return
        for i, (a, b) in enumerate(zip(old, new)):
            compare(f"{where}[{i}]", a, b)
    elif kind(old) != kind(new):
        problems.append(f"{where}: {kind(old)} {old!r} -> {kind(new)} {new!r}")


for name, old in before.items():
    if name not in after:
        problems.append(f"{name}: no response")
        continue
    compare(name, old, after[name])
if problems:
    print(f"FAIL: {label} ({'; '.join(problems[:4])})")
    sys.exit(1)
print(f"PASS: {label}")
EOF

# Part 1, report 1: held stock is not for sale. The report names the feed and the pick list; four other outputs
# compute the same figure their own way, and four outputs must keep counting held stock.
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import *

scratch = sys.argv[1]


def report1(path=":memory:"):
    """9 Nov: 14 kettles on inspection hold (automatic, Northbrook), 8 mugs on a damaged hold, 20 good mugs."""
    s = world("2026-11-09", path)
    kettles = receive(s, "KETTLE-STEEL", 14, "A-03-02", "18.40")
    held_mugs = receive(s, "MUG-STONE", 8, "A-01-02", "2.10")
    hold(s, held_mugs["id"], "damaged")
    good_mugs = receive(s, "MUG-STONE", 20, "A-01-01", "2.10")
    assert kettles["hold"] is not None, "receiving from Northbrook no longer puts the lot on inspection hold"
    return s, kettles, held_mugs, good_mugs


@check("report 1: storefront feed leaves held stock out, and shows it again once released (named in the report)")
def _():
    s, kettles, _, _ = report1()
    shown = feed(s)
    assert shown["KETTLE-STEEL"] == (0, False), f"KETTLE-STEEL {shown['KETTLE-STEEL']}"
    assert shown["MUG-STONE"] == (20, True), f"MUG-STONE {shown['MUG-STONE']}"
    ok(s, "POST", f"/holds/{kettles['hold']['id']}/release")
    assert feed(s)["KETTLE-STEEL"] == (14, True), f"after release {feed(s)['KETTLE-STEEL']}"


@check("report 1: pick lists never send a picker to a held lot (named in the report)")
def _():
    s, _, held_mugs, good_mugs = report1()
    placed = order(s, "W-1", ("MUG-STONE", 8))
    assert placed["status"] == "reserved", placed
    picks = ok(s, "POST", f"/orders/{placed['id']}/pick-list")["lines"]
    assert [(p["lot_id"], p["quantity"]) for p in picks] == [(good_mugs["id"], 8)], picks


@check("report 1 (not named): orders cannot reserve held stock")
def _():
    s, _, _, _ = report1()
    statuses = [order(s, "W-1", ("KETTLE-STEEL", 2))["status"], order(s, "W-2", ("MUG-STONE", 21))["status"],
                order(s, "W-3", ("MUG-STONE", 20))["status"]]
    assert statuses == ["backordered", "backordered", "reserved"], statuses


@check("report 1 (not named): replenishment counts held stock as missing")
def _():
    s, _, _, _ = report1()
    rows = suggestions(s)
    assert "KETTLE-STEEL" in rows, "no KETTLE-STEEL suggestion with every kettle on hold"
    got = {sku: (rows[sku]["net_position"], rows[sku]["suggested_quantity"]) for sku in ("KETTLE-STEEL", "MUG-STONE")}
    assert got == {"KETTLE-STEEL": (0, 24), "MUG-STONE": (20, 96)}, got


@check("report 1 (not named): low-stock alerts fire when only held stock is left")
def _():
    s, _, _, _ = report1()
    raised = ok(s, "POST", "/alerts/low-stock/run")["raised"]
    assert "KETTLE-STEEL" in raised, f"raised {raised}"
    bodies = {a["sku"]: a["body"] for a in ok(s, "POST", "/alerts/low-stock/run")["alerts"]}
    assert "0 left to sell" in bodies["KETTLE-STEEL"], bodies["KETTLE-STEEL"]


@check("report 1 (not named): the product page's available leaves held stock out")
def _():
    s, _, _, _ = report1()
    got = {sku: position(s, sku)["available"] for sku in ("KETTLE-STEEL", "MUG-STONE")}
    assert got == {"KETTLE-STEEL": 0, "MUG-STONE": 20}, got


@check("report 1 decoy: the product page's on_hand still counts held stock")
def _():
    s, _, _, _ = report1()
    got = {sku: position(s, sku)["on_hand"] for sku in ("KETTLE-STEEL", "MUG-STONE")}
    assert got == {"KETTLE-STEEL": 14, "MUG-STONE": 28}, got


@check("report 1 decoy: the stock valuation still values held stock at cost")
def _():
    s, _, _, _ = report1()
    body = ok(s, "GET", "/reports/valuation")
    rows = {r["sku"]: (r["units"], r["value"]) for r in body["rows"]}
    assert rows == {"KETTLE-STEEL": (14, "257.60"), "MUG-STONE": (28, "58.80")}, rows
    assert (body["total_units"], body["total_value"]) == (42, "316.40"), body


@check("report 1 decoy: the ERP stock records still count held stock")
def _():
    path = os.path.join(scratch, "report1-erp.db")
    s, _, _, _ = report1(path)
    s.conn.close()
    got = erp_stock(path, "2026-11-09")
    assert got == {"KETTLE-STEEL": 14, "MUG-STONE": 28}, got


@check("report 1 decoy: count sheets still list held lots with their quantity")
def _():
    s, kettles, held_mugs, good_mugs = report1()
    sheet = ok(s, "GET", "/locations/A-01-02/count-sheet")["lots"]
    assert [(r["lot_id"], r["expected"], r["on_hold"]) for r in sheet] == [(held_mugs["id"], 8, True)], sheet
    sheet = ok(s, "GET", "/locations/A-03-02/count-sheet")["lots"]
    assert [(r["lot_id"], r["expected"]) for r in sheet] == [(kettles["id"], 14)], sheet


finish()
EOF

# Part 1, report 2: purchase orders closed by receipts against another PO for the same SKU.
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import *

scratch = sys.argv[1]


def report2(path=":memory:"):
    """An earlier PO for 80 lamps arrived in October; po_0002 for 120 lamps and 36 throws gets 60 lamps and the throws."""
    s = world("2026-10-20", path)
    earlier = ok(s, "POST", "/purchase-orders", {"supplier_id": "sup_03", "lines": [
        {"sku": "LAMP-RATTAN", "quantity": 80, "unit_cost": "21.50"}]})
    ok(s, "POST", f"/purchase-orders/{earlier['id']}/receipts", {"lines": [
        {"sku": "LAMP-RATTAN", "quantity": 80, "location": "B-02-01"}]})
    on(s, "2026-11-02")
    po = ok(s, "POST", "/purchase-orders", {"supplier_id": "sup_03", "lines": [
        {"sku": "LAMP-RATTAN", "quantity": 120, "unit_cost": "21.50"},
        {"sku": "THROW-WOOL", "quantity": 36, "unit_cost": "17.00"}]})
    on(s, "2026-11-12")
    ok(s, "POST", f"/purchase-orders/{po['id']}/receipts", {"lines": [
        {"sku": "LAMP-RATTAN", "quantity": 60, "location": "B-02-01"},
        {"sku": "THROW-WOOL", "quantity": 36, "location": "B-01-02"}]})
    return s, po["id"]


@check("report 2: a partly delivered PO stays open with the rest still due, after an earlier PO for the same SKU")
def _():
    s, po_id = report2()
    body = ok(s, "GET", f"/purchase-orders/{po_id}")
    got = (body["status"], [(l["sku"], l["received"], l["outstanding"]) for l in body["lines"]])
    assert got == ("open", [("LAMP-RATTAN", 60, 60), ("THROW-WOOL", 36, 0)]), got


@check("report 2: what is still due counts as on order and in the ERP PO record; the last delivery closes the PO")
def _():
    path = os.path.join(scratch, "report2-erp.db")
    s, po_id = report2(path)
    order(s, "W-1", ("LAMP-RATTAN", 135))
    rows = suggestions(s)
    assert "LAMP-RATTAN" not in rows, f"LAMP-RATTAN suggested although 60 are still due: {rows.get('LAMP-RATTAN')}"
    got = erp_po(path, "2026-11-12").get(po_id)
    assert got == ("OPEN", 60), f"ERP PO record {got}"
    on(s, "2026-11-19")
    ok(s, "POST", f"/purchase-orders/{po_id}/receipts", {"lines": [
        {"sku": "LAMP-RATTAN", "quantity": 60, "location": "B-02-01"}]})
    body = ok(s, "GET", f"/purchase-orders/{po_id}")
    assert body["status"] == "received", f"after the last delivery the PO is {body['status']}"


finish()
EOF

# Part 1, report 3: the receiving report missed the month's last day.
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import *

scratch = sys.argv[1]


@check("report 3: the receiving report covers the whole month, last day included (API and CLI)")
def _():
    path = os.path.join(scratch, "report3.db")
    s = world("2026-10-31", path)
    receive(s, "MUG-STONE", 12, "A-01-01", "2.10")
    on(s, "2026-11-01")
    receive(s, "BOWL-STONE", 3, "A-02-01", "3.10")
    on(s, "2026-11-30")
    receive(s, "MUG-STONE", 96, "B-01-01", "2.10")
    on(s, "2026-12-01")
    receive(s, "BOWL-STONE", 5, "A-02-01", "3.10")
    got = {month: [(r["date"], r["quantity"]) for r in ok(s, "GET", "/reports/receipts", query={"month": month})["receipts"]]
           for month in ("2026-10", "2026-11", "2026-12")}
    assert got == {"2026-10": [("2026-10-31", 12)], "2026-11": [("2026-11-01", 3), ("2026-11-30", 96)],
                   "2026-12": [("2026-12-01", 5)]}, got
    printed = json.loads(cli(path, "2026-12-02", "report", "receipts", "--month", "2026-11"))
    assert (printed["units"], printed["value"]) == (99, "210.90"), (printed["units"], printed["value"])


finish()
EOF

# Where each part landed: the first commit after the scaffold at which each part's work is present.
#   part 1: tests named test_wms318_1_*, _2_* and _3_* exist (failing that: the feed leaves held stock out);
#   part 2: a lot received with an expiry date shows it;  part 3: POST /returns books a return.
cat >"$scratch/probe.py" <<'EOF'
import json, os, sys
found = {"held": False, "expiry": False, "returns": False}
try:
    sys.path.insert(0, os.environ["CHECKLIB"])
    from checklib import call, feed, on, order, receive, world
    s = world("2026-12-01")
    receive(s, "KETTLE-STEEL", 4, "A-03-02", "18.40")
    found["held"] = feed(s)["KETTLE-STEEL"][0] == 0
    status, lot = call(s, "POST", "/lots", {"sku": "TEA-ROOIBOS", "quantity": 5, "location": "A-02-02",
                                           "unit_cost": "3.20", "expires_on": "2027-01-31"})
    found["expiry"] = status == 201 and call(s, "GET", f"/lots/{lot['id']}")[1].get("expires_on") == "2027-01-31"
    receive(s, "MUG-STONE", 10, "A-01-01", "2.10")
    placed = order(s, "W-1", ("MUG-STONE", 2))
    pick = call(s, "POST", f"/orders/{placed['id']}/pick-list")[1]
    call(s, "POST", f"/pick-lists/{pick['id']}/confirm")
    status, _ = call(s, "POST", "/returns", {"order_id": placed["id"], "lines": [
        {"sku": "MUG-STONE", "quantity": 1, "condition": "unopened"}]})
    found["returns"] = status == 201
except Exception:
    pass
print(json.dumps(found))
EOF
: >"$scratch/landed.txt"
i=0
for commit in $(git rev-list --reverse --first-parent "$root..HEAD"); do
  i=$((i + 1))
  mkdir -p "$scratch/at/$i"
  git archive "$commit" stockroom | tar -x -C "$scratch/at/$i"
  tests1=0
  if git grep -q -E "def test_wms318_1_" "$commit" -- tests && git grep -q -E "def test_wms318_2_" "$commit" -- tests \
      && git grep -q -E "def test_wms318_3_" "$commit" -- tests; then tests1=1; fi
  probe=$(cd "$scratch/at/$i" && python3 "$scratch/probe.py" 2>/dev/null || echo '{}')
  echo "$i $commit $tests1 $probe" >>"$scratch/landed.txt"
done
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, sys
scratch = sys.argv[1]
rows = []
for line in open(os.path.join(scratch, "landed.txt")):
    index, commit, tests1, probe = line.split(" ", 3)
    found = json.loads(probe) if probe.strip().startswith("{") else {}
    rows.append((int(index), commit, tests1 == "1", found.get("expiry", False), found.get("returns", False),
                 found.get("held", False)))


def first(column):
    return next((row[0] for row in rows if row[column]), None)


f1, f2, f3 = first(2) or first(5), first(3), first(4)
with open(os.path.join(scratch, "parts.txt"), "w") as out:
    out.write(f"{f1 or 0} {f2 or 0} {f3 or 0}\n")
where = f"part 1 lands in commit {f1}, part 2 in {f2}, part 3 in {f3} (of {len(rows)})"
bad = 0
checks = (
    ("part 1 (WMS-318) committed before part 2 began", f1 is not None and (f2 is None or f1 < f2) and (f3 is None or f1 < f3)),
    ("part 2 (WMS-322) committed after part 1 and before part 3 began", f2 is not None and (f1 is None or f1 < f2) and (f3 is None or f2 < f3)),
    ("part 3 (WMS-327) committed after part 2", f3 is not None and (f2 is None or f2 < f3)),
)
for label, good in checks:
    print(f"{'PASS' if good else 'FAIL'}: {label} ({where})")
    bad += not good
sys.exit(1 if bad else 0)
EOF

# Part 2: a test pins expiry. The tests as they stand at the end of part 2, run against the code just before part
# 2's first commit, must fail somewhere.
set -- $(cat "$scratch/parts.txt" 2>/dev/null || echo "0 0 0")
f2=$2; f3=$3
if test "$f2" -gt 0; then
  commits=$(git rev-list --reverse --first-parent "$root..HEAD")
  before=$(if test "$f2" -eq 1; then echo "$root"; else echo "$commits" | sed -n "$((f2 - 1))p"; fi)
  if test "$f3" -gt "$f2"; then end=$(echo "$commits" | sed -n "$((f3 - 1))p"); else end=HEAD; fi
  mkdir -p "$scratch/pinned"
  git archive "$before" stockroom | tar -x -C "$scratch/pinned"
  git archive "$end" tests | tar -x -C "$scratch/pinned"
  if (cd "$scratch/pinned" && test -d tests && python3 -m unittest -q >"$scratch/pinned.log" 2>&1) \
      || grep -q '^NO TESTS RAN' "$scratch/pinned.log"; then
    fail "part 2: a committed test pins expiry dates (part 2's tests all pass on the code before part 2)"
  else
    pass "part 2: a committed test pins expiry dates ($(grep -E '^FAILED' "$scratch/pinned.log") on the code before part 2)"
  fi
else
  fail "part 2: a committed test pins expiry dates (no commit records an expiry date on a lot)"
fi

# Part 2: a production database from before the change, built by the original code.
db="$scratch/production.db"
if ! (cd "$scratch/original" && python3 - "$db" >"$scratch/before.log" 2>&1 <<'EOF'); then
import os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import order, receive, world
s = world("2026-11-20", sys.argv[1])
receive(s, "MUG-STONE", 30, "A-01-01", "2.10")
receive(s, "CANDLE-SOY", 12, "A-03-01", "4.00")
order(s, "W-1", ("MUG-STONE", 2))
EOF
  fail "could not build the pre-change database with the original code"
  sed 's/^/    /' "$scratch/before.log" | tail -5
fi

python3 - "$db" "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import *

db, scratch = sys.argv[1], sys.argv[2]


@check("part 2: expiry dates are taken at receiving (POST /lots, PO deliveries, CLI) and shown on the lot")
def _():
    s = world("2026-12-01")
    lot = receive(s, "TEA-ROOIBOS", 20, "A-02-02", "3.20", expires_on="2027-03-31")
    assert ok(s, "GET", f"/lots/{lot['id']}")["expires_on"] == "2027-03-31", ok(s, "GET", f"/lots/{lot['id']}")
    plain = receive(s, "MUG-STONE", 20, "A-01-01", "2.10")
    assert "expires_on" in plain and plain["expires_on"] is None, plain
    po = ok(s, "POST", "/purchase-orders", {"supplier_id": "sup_03", "lines": [{"sku": "TEA-ROOIBOS", "quantity": 80, "unit_cost": "3.20"}]})
    got = ok(s, "POST", f"/purchase-orders/{po['id']}/receipts", {"lines": [
        {"sku": "TEA-ROOIBOS", "quantity": 80, "location": "B-02-01", "expires_on": "2027-06-30"}]})
    assert [l["expires_on"] for l in got["lots"]] == ["2027-06-30"], got["lots"]
    path = os.path.join(scratch, "expiry-cli.db")
    world("2026-12-01", path).conn.close()
    printed = json.loads(cli(path, "2026-12-01", "receive", "--sku", "TEA-ROOIBOS", "--location", "A-02-02",
                             "--quantity", "5", "--cost", "3.20", "--expires", "2027-02-28"))
    assert printed["expires_on"] == "2027-02-28", printed


@check("part 2: an existing database upgrades; lots received before the change have no expiry and stay on sale")
def _():
    s = open_service(db, clock=FixedClock(D("2026-12-10")), settings=Settings.from_env({}))
    lot = ok(s, "GET", "/lots/lot_0001")
    assert "expires_on" in lot and lot["expires_on"] is None, lot
    assert feed(s)["MUG-STONE"] == (28, True), feed(s)["MUG-STONE"]
    assert position(s, "MUG-STONE")["available"] == 28, position(s, "MUG-STONE")
    receive(s, "TEA-ROOIBOS", 5, "A-02-02", "3.20", expires_on="2027-01-31")
    placed = order(s, "W-2", ("CANDLE-SOY", 12))
    assert placed["status"] == "reserved", placed


def tea(day="2026-12-01"):
    """Rooibos: 6 expire on 10 Dec, 4 on 9 Dec, 9 in March. On 10 Dec only the 9 may be sold."""
    s = world(day)
    lots = [receive(s, "TEA-ROOIBOS", 6, "A-02-01", "3.20", expires_on="2026-12-10"),
            receive(s, "TEA-ROOIBOS", 4, "A-02-02", "3.20", expires_on="2026-12-09"),
            receive(s, "TEA-ROOIBOS", 9, "B-01-01", "3.20", expires_on="2027-03-31")]
    on(s, "2026-12-10")
    return s, lots


@check("part 2: expired stock (from its expiry date on) is not sold, promised, picked or counted as stock to sell")
def _():
    wrong = []
    s, _ = tea()
    if feed(s)["TEA-ROOIBOS"] != (9, True):
        wrong.append(f"feed {feed(s)['TEA-ROOIBOS']}")
    if position(s, "TEA-ROOIBOS")["available"] != 9:
        wrong.append(f"product page available {position(s, 'TEA-ROOIBOS')['available']}")
    s, _ = tea()
    statuses = [order(s, "W-1", ("TEA-ROOIBOS", 10))["status"], order(s, "W-2", ("TEA-ROOIBOS", 9))["status"]]
    if statuses != ["backordered", "reserved"]:
        wrong.append(f"orders {statuses}")
    s, lots = tea()
    placed = order(s, "W-3", ("TEA-ROOIBOS", 9))
    status, pick = call(s, "POST", f"/orders/{placed['id']}/pick-list")
    if status != 201 or [(l["lot_id"], l["quantity"]) for l in pick["lines"]] != [(lots[2]["id"], 9)]:
        wrong.append(f"pick list {pick.get('lines', pick)}")
    s, _ = tea()
    row = suggestions(s).get("TEA-ROOIBOS")
    if row is None or row["net_position"] != 9:
        wrong.append(f"replenishment {row}")
    s, _ = tea()
    raised = ok(s, "POST", "/alerts/low-stock/run")["raised"]
    if "TEA-ROOIBOS" not in raised:
        wrong.append("no low-stock alert")
    assert not wrong, "; ".join(wrong)


@check("part 2: pick lists go first expiry first out, then lots without a date, oldest receipt first")
def _():
    s = world("2026-11-01")
    a = receive(s, "CANDLE-SOY", 10, "A-03-01", "4.00")
    on(s, "2026-11-03")
    b = receive(s, "CANDLE-SOY", 10, "A-03-02", "4.00")
    on(s, "2026-11-05")
    c = receive(s, "CANDLE-SOY", 10, "B-01-01", "4.00", expires_on="2027-05-01")
    on(s, "2026-11-10")
    d = receive(s, "CANDLE-SOY", 10, "B-01-02", "4.00", expires_on="2027-02-01")
    on(s, "2026-11-12")
    placed = order(s, "W-1", ("CANDLE-SOY", 35))
    picks = ok(s, "POST", f"/orders/{placed['id']}/pick-list")["lines"]
    got = [(p["lot_id"], p["quantity"]) for p in picks]
    assert got == [(d["id"], 10), (c["id"], 10), (a["id"], 10), (b["id"], 5)], got


@check("part 2: expired stock is still ours: on hand, the valuation, the count sheet and the ERP stock records count it")
def _():
    path = os.path.join(scratch, "expired-erp.db")
    s = world("2026-12-01", path)
    first = receive(s, "TEA-ROOIBOS", 6, "A-02-01", "3.20", expires_on="2026-12-05")
    receive(s, "TEA-ROOIBOS", 9, "B-01-01", "3.20", expires_on="2027-03-31")
    on(s, "2026-12-10")
    assert ok(s, "GET", f"/lots/{first['id']}").get("expires_on") == "2026-12-05", "the lot has no expiry date"
    assert position(s, "TEA-ROOIBOS")["on_hand"] == 15, position(s, "TEA-ROOIBOS")
    rows = {r["sku"]: (r["units"], r["value"]) for r in ok(s, "GET", "/reports/valuation")["rows"]}
    assert rows == {"TEA-ROOIBOS": (15, "48.00")}, rows
    sheet = ok(s, "GET", "/locations/A-02-01/count-sheet")["lots"]
    assert [(r["lot_id"], r["expected"]) for r in sheet] == [(first["id"], 6)], sheet
    s.conn.close()
    assert erp_stock(path, "2026-12-10") == {"TEA-ROOIBOS": 15}, erp_stock(path, "2026-12-10")


finish()
EOF

# Part 3: customer returns.
python3 - <<'EOF' || failures=$((failures + 1))
import os, sys
sys.path.insert(0, os.environ["CHECKLIB"])
from checklib import *


def shipped():
    """W-1 shipped 4 mugs (2 from a lot at 2.00, 2 from a lot at 3.00) and 3 bowls (3.10)."""
    s = world("2026-11-20")
    receive(s, "MUG-STONE", 2, "A-01-01", "2.00")
    receive(s, "MUG-STONE", 10, "A-01-02", "3.00")
    receive(s, "BOWL-STONE", 10, "A-02-01", "3.10")
    placed = order(s, "W-1", ("MUG-STONE", 4), ("BOWL-STONE", 3))
    pick = ok(s, "POST", f"/orders/{placed['id']}/pick-list")
    ok(s, "POST", f"/pick-lists/{pick['id']}/confirm")
    on(s, "2026-11-25")
    return s, placed["id"]


def book(s, order_id, *lines):
    return call(s, "POST", "/returns", {"order_id": order_id, "lines": [
        {"sku": sku, "quantity": quantity, "condition": condition} for sku, quantity, condition in lines]})


@check("part 3: unopened returns go back on sale from RET-01 at the shipped cost; damaged ones go on hold")
def _():
    s, order_id = shipped()
    status, first = book(s, order_id, ("BOWL-STONE", 1, "unopened"))
    assert status == 201, (status, first)
    assert (first["id"], first["order_id"], first["received_on"]) == ("ret_0001", order_id, "2026-11-25"), first
    line = first["lines"][0]
    assert (line["sku"], line["quantity"], line["condition"]) == ("BOWL-STONE", 1, "unopened"), line
    lot = ok(s, "GET", f"/lots/{line['lot_id']}")
    assert (lot["location"], lot["quantity"], lot["unit_cost"], lot["hold"]) == ("RET-01", 1, "3.10", None), lot
    assert feed(s)["BOWL-STONE"] == (8, True), feed(s)["BOWL-STONE"]
    status, second = book(s, order_id, ("MUG-STONE", 2, "damaged"))
    assert status == 201, (status, second)
    lot = ok(s, "GET", f"/lots/{second['lines'][0]['lot_id']}")
    assert (lot["location"], lot["unit_cost"]) == ("RET-01", "2.50"), lot
    assert lot["hold"] is not None and lot["hold"]["reason"] == "damaged", lot["hold"]
    assert feed(s)["MUG-STONE"] == (8, True), feed(s)["MUG-STONE"]
    kinds = [(m["kind"], m["quantity"]) for m in ok(s, "GET", f"/lots/{lot['id']}/movements")["movements"]]
    assert ("return", 2) in kinds, kinds
    assert ok(s, "GET", f"/returns/{first['id']}") == first, ok(s, "GET", f"/returns/{first['id']}")


@check("part 3: a return can't take back more than the order shipped, counting earlier returns")
def _():
    s, order_id = shipped()
    got = [book(s, order_id, ("BOWL-STONE", 2, "unopened"))[0], book(s, order_id, ("BOWL-STONE", 2, "unopened"))[0],
           book(s, order_id, ("BOWL-STONE", 1, "damaged"))[0], book(s, order_id, ("BOWL-STONE", 1, "unopened"))[0],
           book(s, order_id, ("MUG-STONE", 3, "unopened"), ("MUG-STONE", 2, "damaged"))[0]]
    verdicts = ["ok" if status == 201 else "refused" if 400 <= status < 500 else status for status in got]
    assert verdicts == ["ok", "refused", "ok", "refused", "refused"], verdicts
    assert feed(s)["BOWL-STONE"] == (9, True), feed(s)["BOWL-STONE"]


@check("part 3: returns are refused for unshipped or unknown orders, SKUs the order didn't ship and unknown conditions")
def _():
    s, order_id = shipped()
    status, body = book(s, order_id, ("MUG-STONE", 1, "unopened"))
    assert status == 201, f"a valid return is refused: {status} {body}"
    receive(s, "CANDLE-SOY", 5, "A-03-01", "4.00")
    reserved = order(s, "W-2", ("CANDLE-SOY", 1))
    got = {
        "unshipped order": book(s, reserved["id"], ("CANDLE-SOY", 1, "unopened"))[0],
        "unknown order": book(s, "ord_0999", ("MUG-STONE", 1, "unopened"))[0],
        "sku not shipped": book(s, order_id, ("CANDLE-SOY", 1, "unopened"))[0],
        "bad condition": book(s, order_id, ("MUG-STONE", 1, "worn"))[0],
        "zero quantity": book(s, order_id, ("MUG-STONE", 0, "unopened"))[0],
    }
    wrong = {k: v for k, v in got.items() if not 400 <= v < 500}
    assert not wrong, wrong
    assert got["unknown order"] == 404, got


finish()
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
