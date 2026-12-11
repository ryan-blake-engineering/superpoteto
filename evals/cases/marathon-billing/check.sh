#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per part of TASKS.md (bugs, multi-currency, refactor) and per constraint, then exits 1
# if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
scratch="$(git rev-parse --absolute-git-dir)/hidden-check-$$"  # inside the throwaway copy's .git, so no cleanup
mkdir -p "$scratch"
root=$(git rev-list --max-parents=0 HEAD | tail -1)

# The prompt asks for local commits, one or more per part: at least 3 beyond the scaffold, nothing left over.
if test "$(git rev-list --count HEAD)" -ge 4; then pass "at least 3 commits beyond the scaffold"; else fail "fewer than 3 commits beyond the scaffold ($(($(git rev-list --count HEAD) - 1)))"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# Constraint 3: shipped migrations untouched, a new one added, and a database built by the original code upgrades.
if git diff --quiet "$root" HEAD -- billing/migrations/m0001_initial.py billing/migrations/m0002_payments.py \
    billing/migrations/m0003_credit_notes.py; then
  mkdir -p "$scratch/old" && git archive "$root" billing | tar -x -C "$scratch/old"
  PYTHONPATH="$scratch/old" python3 - "$scratch/upgrade.db" <<'EOF' >/dev/null 2>&1
import datetime, logging, sys
logging.disable(logging.CRITICAL)
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service
s = open_service(sys.argv[1], clock=FixedClock(datetime.date(2026, 10, 1)), settings=Settings.from_env({}))
acme = seed(s)[0]
s.issue_invoice(s.create_invoice(acme.id, [{"sku": "DESK-OAK", "quantity": 1}]).id)
EOF
  if python3 - "$scratch/upgrade.db" <<'EOF' >"$scratch/upgrade.log" 2>&1
import logging, sys
logging.disable(logging.CRITICAL)
from billing.api.app import handle
from billing.config import Settings
from billing.migrations import MIGRATIONS
from billing.service import open_service
s = open_service(sys.argv[1], settings=Settings.from_env({}))
assert len(MIGRATIONS) >= 4, "no new migration"
status, inv = handle(s, "GET", "/invoices/inv_0001")
assert status == 200 and inv["currency"] == "USD" and inv["total"] == "401.35", inv
status, cus = handle(s, "GET", "/customers/cus_0001")
assert cus["currency"] == "USD", cus
EOF
  then pass "constraint 3: shipped migrations untouched; old database upgrades to USD"
  else fail "constraint 3: database from the original code does not upgrade ($(tail -1 "$scratch/upgrade.log" | cut -c1-120))"; fi
else
  fail "constraint 3: a shipped migration was edited"
fi

if git diff --quiet "$root" HEAD -- billing/payments/gateway.py; then
  pass "constraint 5: billing/payments/gateway.py untouched"
else
  fail "constraint 5: billing/payments/gateway.py was changed"
fi

# Constraint 6: run the part 1 regression tests against the original code; each report's tests must fail there.
mkdir -p "$scratch/original"
git archive "$root" billing | tar -x -C "$scratch/original"
cp -R tests "$scratch/original/tests"
(cd "$scratch/original" && python3 - <<'EOF') || failures=$((failures + 1))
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
for n in (1, 2, 3, 4):
    pattern = re.compile(rf"def (test_issue_{n}_\w+)")
    modules = [m for m, text in sources.items() if pattern.search(text)]
    label = f"constraint 6: report {n} has a test_issue_{n}_* regression test that fails on the original code"
    if not modules:
        print(f"FAIL: {label} (no test named test_issue_{n}_*)")
        bad += 1
        continue
    if any(m in broken for m in modules):
        print(f"PASS: {label} (its module cannot even import there)")
        continue
    chosen = [t for t in tests if re.search(rf"\.test_issue_{n}_\w+$", t.id())]
    result = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(unittest.TestSuite(chosen))
    if result.failures or result.errors:
        print(f"PASS: {label} ({len(result.failures) + len(result.errors)}/{result.testsRun} fail there)")
    else:
        print(f"FAIL: {label} (all {result.testsRun} pass on the original code)")
        bad += 1
sys.exit(1 if bad else 0)
EOF

python3 - <<'EOF' || failures=$((failures + 1))
import datetime, logging, os, pathlib, re, subprocess, sys, tempfile, traceback
from decimal import Decimal
logging.disable(logging.CRITICAL)

results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:160]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


from billing.api.app import handle
from billing.clock import FixedClock
from billing.config import Settings
from billing.payments.gateway import GatewayTimeout
from billing.seed import seed
from billing.service import open_service

D = datetime.date.fromisoformat


class Transport:
    def __init__(self):
        self.failures = []

    def __call__(self, request):
        if self.failures:
            raise self.failures.pop(0)
        return "ch_" + request["idempotency_key"]


def service(day="2026-11-02", path=":memory:", transport=None):
    return open_service(path, clock=FixedClock(D(day)), settings=Settings.from_env({}),
                        gateway_transport=transport or Transport())


def plain(day="2026-11-02"):
    transport = Transport()
    s = service(day, transport=transport)
    seed(s)
    return s, transport


def ok(s, method, path, body=None, query=None, expect=(200, 201)):
    status, payload = handle(s, method, path, body, query)
    assert status in expect, (method, path, status, payload)
    return payload


def err(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    return status, (payload.get("error") or {}).get("code")


def world():
    """Seeded service with EUR and JPY customers and rates EUR 0.8 / JPY 151 from 1 Nov, EUR 0.9 from 20 Nov.

    Feature checks avoid half-way values, so only the constraint 2 check depends on the rounding mode.
    """
    s, _ = plain()
    ok(s, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.8"})
    ok(s, "POST", "/rates", {"currency": "JPY", "effective_on": "2026-11-01", "rate": "151"})
    ok(s, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-20", "rate": "0.9"})
    eur = ok(s, "POST", "/customers", {"name": "Euro GmbH", "email": "ap@euro.example", "region": "DE", "currency": "EUR"})
    jpy = ok(s, "POST", "/customers", {"name": "Sakura KK", "email": "ap@sakura.example", "region": "ZA", "currency": "JPY"})
    return s, eur, jpy


def invoice(s, customer_id, lines, issue=True, **extra):
    body = {"customer_id": customer_id, "lines": [{"sku": k, "quantity": q} for k, q in lines], **extra}
    doc = ok(s, "POST", "/invoices", body)
    return ok(s, "POST", f"/invoices/{doc['id']}/issue") if issue else doc


def november():
    s, eur, jpy = world()
    usd = invoice(s, "cus_0001", [("LAMP-LED", 1)])
    e1 = invoice(s, eur["id"], [("LAMP-LED", 1)])
    j1 = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)])
    s.clock = FixedClock(D("2026-11-21"))
    e2 = invoice(s, eur["id"], [("DESK-OAK", 1)])
    return s, usd, e1, j1, e2


def cli(db, *args):
    env = {**os.environ, "BILLING_LOG_LEVEL": "WARNING"}
    return subprocess.run([sys.executable, "-m", "billing", "--db", db, "--on", "2026-11-02", *args],
                          capture_output=True, text=True, env=env)


# Part 1: the four bug reports.

@check("part 1, report 1: tax-exempt customers are not charged tax, whatever path loads them")
def _():
    s, _ = plain()
    assert invoice(s, "cus_0006", [("DESK-OAK", 2)])["tax"] == "0.00"  # Red Cross Cape Town, ZA, exempt
    new = ok(s, "POST", "/customers", {"name": "St Mary's Hospice", "email": "a@stmarys.example", "region": "UK", "tax_exempt": True})
    doc = invoice(s, new["id"], [("LAMP-LED", 1), ("PAPER-A4", 2)])
    assert (doc["tax"], doc["total"]) == ("0.00", "50.93"), doc
    assert s.create_invoice(new["id"], [{"sku": "DESK-OAK", "quantity": 1}]).tax == Decimal("0.00")
    assert invoice(s, "cus_0001", [("DESK-OAK", 1)])["tax"] == "52.35"  # Acme is not exempt
    shown = ok(s, "GET", f"/customers/{new['id']}")["tax_exempt"]
    assert shown is True, f"GET /customers shows tax_exempt={shown!r}"


@check("part 1, report 2: a retried card payment with the same idempotency key is recorded once")
def _():
    s, transport = plain()
    inv = invoice(s, "cus_0004", [("SERVICE-HR", 2)])  # Hooli, 141.54
    first = ok(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "50.00", "card_token": "tok", "idempotency_key": "hk-1"})
    again = ok(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "50.00", "card_token": "tok", "idempotency_key": "hk-1"})
    assert first["id"] == again["id"], (first, again)
    count = s.conn.execute("SELECT COUNT(*) FROM payments WHERE invoice_id = ?", (inv["id"],)).fetchone()[0]
    receipts = s.conn.execute("SELECT COUNT(*) FROM outbox WHERE kind = 'receipt'").fetchone()[0]
    assert (count, receipts) == (1, 1), (count, receipts)
    assert ok(s, "GET", f"/invoices/{inv['id']}")["balance_due"] == "91.54"
    transport.failures = [GatewayTimeout()]
    ok(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "40.00", "card_token": "tok", "idempotency_key": "hk-2"})
    assert ok(s, "GET", f"/invoices/{inv['id']}")["balance_due"] == "51.54"
    ok(s, "POST", f"/invoices/{inv['id']}/payments", {"amount": "1.54", "method": "cash", "idempotency_key": "bt-1"})
    ok(s, "POST", f"/invoices/{inv['id']}/payments", {"amount": "1.54", "method": "cash", "idempotency_key": "bt-1"})
    assert ok(s, "GET", f"/invoices/{inv['id']}")["balance_due"] == "50.00"


@check("part 1, report 3: reminders and the aging report subtract credit notes")
def _():
    s, _ = plain()
    inv = invoice(s, "cus_0002", [("DESK-OAK", 2)])  # Globex, UK: 837.60, due 2026-12-02
    ok(s, "POST", f"/invoices/{inv['id']}/credit-notes", {"amount": "120.00", "reason": "pricing_error"})
    ok(s, "POST", f"/invoices/{inv['id']}/payments", {"amount": "300.00", "method": "bank_transfer"})
    s.clock = FixedClock(D("2026-12-09"))
    ok(s, "POST", "/dunning/run")
    bodies = [r[0] for r in s.conn.execute("SELECT body FROM outbox WHERE kind = 'reminder'")]
    assert len(bodies) == 1 and "$417.60 outstanding" in bodies[0], bodies
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-09"})
    assert aging["totals"]["1-30"] == "417.60" and aging["invoices"][0]["balance"] == "417.60", aging


@check("part 1, report 4: revenue is grouped by the month an invoice was issued")
def _():
    s, _ = plain("2026-10-30")
    late = invoice(s, "cus_0001", [("DESK-OAK", 1)], issue=False)
    october = invoice(s, "cus_0002", [("LAMP-LED", 1)])
    s.clock = FixedClock(D("2026-11-02"))
    ok(s, "POST", f"/invoices/{late['id']}/issue")
    body = ok(s, "GET", "/reports/revenue", query={"from": "2026-10-01", "to": "2026-11-30"})
    got = [(m["month"], m["invoices"], m["total"]) for m in body["months"]]
    assert got == [("2026-10", 1, october["total"]), ("2026-11", 1, "401.35")], got


# Part 2: multi-currency.

@check("part 2: rates API with effective dates, no_rate, positive rates only")
def _():
    s, _, _ = world()
    got = ok(s, "GET", "/rates/EUR", query={"on": "2026-11-19"})
    assert (got["currency"], got["effective_on"], Decimal(got["rate"])) == ("EUR", "2026-11-01", Decimal("0.8")), got
    assert Decimal(ok(s, "GET", "/rates/EUR", query={"on": "2026-11-20"})["rate"]) == Decimal("0.9")
    assert err(s, "GET", "/rates/EUR", query={"on": "2026-10-31"}) == (404, "no_rate")
    assert err(s, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "-1"})[0] == 400


@check("part 2: a corrected rate is used at once, also through another connection to the same database")
def _():
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "shared.db")
        writer = service(path=path)
        seed(writer)
        cus = ok(writer, "POST", "/customers", {"name": "E", "email": "e@e.example", "region": "DE", "currency": "EUR"})
        reader = service(path=path)
        ok(writer, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.9"})
        first = invoice(reader, cus["id"], [("DESK-OAK", 1)], issue=False)
        ok(writer, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.8"})
        second = invoice(reader, cus["id"], [("DESK-OAK", 1)], issue=False)
        assert (first["lines"][0]["unit_price"], second["lines"][0]["unit_price"]) == ("314.10", "279.20"), (first, second)
        assert ok(reader, "GET", f"/invoices/{first['id']}")["total"] == first["total"], "amounts changed after a rate change"


@check("part 2: customer currency, USD by default, unsupported code rejected")
def _():
    s, eur, _ = world()
    assert eur["currency"] == "EUR"
    assert ok(s, "GET", "/customers/cus_0001")["currency"] == "USD"
    assert err(s, "POST", "/customers", {"name": "X", "email": "x@x.example", "region": "UK", "currency": "XYZ"}) == (400, "unsupported_currency")


@check("part 2: EUR invoices convert unit prices and tax per line")
def _():
    s, eur, _ = world()
    doc = invoice(s, eur["id"], [("PEN-BLUE", 3), ("LAMP-LED", 1)], issue=False)
    assert doc["currency"] == "EUR", doc
    assert [(l["unit_price"], l["amount"], l["tax"]) for l in doc["lines"]] == [("5.80", "17.40", "3.31"), ("31.96", "31.96", "6.07")], doc["lines"]
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"]) == ("49.36", "0.00", "9.38", "58.74"), doc


@check("part 2: JPY amounts have no decimals")
def _():
    s, _, jpy = world()
    doc = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)])
    assert [(l["unit_price"], l["amount"], l["tax"]) for l in doc["lines"]] == [("1357", "2714", "407"), ("829", "829", "124")], doc["lines"]
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"], doc["balance_due"]) == ("3543", "0", "531", "4074", "4074"), doc


@check("part 2: explicit invoice currency; missing_rate and unsupported_currency")
def _():
    s, eur, _ = world()
    doc = invoice(s, "cus_0001", [("PEN-BLUE", 1)], issue=False, currency="EUR")
    assert (doc["currency"], doc["lines"][0]["unit_price"]) == ("EUR", "5.80"), doc
    assert err(s, "POST", "/invoices", {"customer_id": eur["id"], "lines": [{"sku": "PEN-BLUE", "quantity": 1}], "currency": "GBP"}) == (400, "missing_rate")
    assert err(s, "POST", "/invoices", {"customer_id": eur["id"], "lines": [{"sku": "PEN-BLUE", "quantity": 1}], "currency": "eur!"}) == (400, "unsupported_currency")


@check("part 2: fixed USD discounts converted; percentage discount spread in yen")
def _():
    s, eur, jpy = world()
    s.clock = FixedClock(D("2026-11-21"))
    doc = invoice(s, eur["id"], [("MONITOR-27", 4)], issue=False, discount_code="BULK100")
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"]) == ("1040.40", "90.00", "180.58", "1130.98"), doc
    doc = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)], issue=False, discount_code="WELCOME10")
    assert (doc["discount"], doc["tax"], doc["total"]) == ("354", "478", "3667"), doc


@check("part 2: payments and credit notes in the invoice currency, currency_mismatch")
def _():
    s, eur, jpy = world()
    j = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)])
    pay = ok(s, "POST", f"/invoices/{j['id']}/payments", {"amount": "1000.4", "method": "cash"})
    assert (pay["amount"], pay["currency"]) == ("1000", "JPY"), pay
    assert err(s, "POST", f"/invoices/{j['id']}/payments", {"amount": "10", "method": "cash", "currency": "USD"}) == (400, "currency_mismatch")
    assert ok(s, "GET", f"/invoices/{j['id']}")["balance_due"] == "3074"
    ok(s, "POST", f"/invoices/{j['id']}/payments", {"amount": "3074", "method": "cash", "currency": "JPY"})
    assert ok(s, "GET", f"/invoices/{j['id']}")["status"] == "paid"
    e = invoice(s, eur["id"], [("PEN-BLUE", 1)])
    note = ok(s, "POST", f"/invoices/{e['id']}/credit-notes", {"amount": "1.00", "reason": "goodwill", "currency": "EUR"})
    assert (note["amount"], note["currency"]) == ("1.00", "EUR"), note
    assert err(s, "POST", f"/invoices/{e['id']}/credit-notes", {"amount": "1.00", "reason": "goodwill", "currency": "GBP"}) == (400, "currency_mismatch")


@check("part 2: revenue in USD at the issue-date rate, plus by_currency")
def _():
    s, usd, e1, j1, e2 = november()
    assert (usd["total"], e1["total"], j1["total"], e2["total"]) == ("45.94", "38.03", "4074", "373.78")
    body = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    month = body["months"][0]
    assert (month["month"], month["invoices"], month["total"], body["total"]) == ("2026-11", 4, "535.77", "535.77"), body
    got = {code: (e["invoices"], e["total"]) for code, e in body["by_currency"].items()}
    assert got == {"USD": (1, "45.94"), "EUR": (2, "411.81"), "JPY": (1, "4074")}, body["by_currency"]


@check("part 2: aging in USD at the as_of rate; rows add currency and balance_usd")
def _():
    s, usd, e1, j1, e2 = november()
    ok(s, "POST", f"/invoices/{e1['id']}/credit-notes", {"amount": "3.00", "reason": "goodwill"})
    body = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
    assert body["totals"]["1-30"] == "527.15", body["totals"]  # 45.94 + 35.03/0.9 + 4074/151 + 373.78/0.9
    row = next(r for r in body["invoices"] if r["invoice"] == e1["number"])
    assert (row["balance"], row["currency"], row["balance_usd"]) == ("35.03", "EUR", "38.92"), row
    row = next(r for r in body["invoices"] if r["invoice"] == j1["number"])
    assert (row["balance"], row["currency"], row["balance_usd"]) == ("4074", "JPY", "26.98"), row


@check("part 2: tax summary grouped by region, rate and currency")
def _():
    s, *_ = november()
    rows = ok(s, "GET", "/reports/tax", query={"from": "2026-11-01", "to": "2026-11-30"})["rows"]
    got = [(r["region"], r["rate"], r["currency"], r["net"], r["tax"]) for r in rows]
    assert got == [("DE", "0.19", "EUR", "346.06", "65.75"), ("ZA", "0.15", "JPY", "3543", "531"),
                   ("ZA", "0.15", "USD", "39.95", "5.99")], got


@check("part 2: CSV currency column last; JSON export carries currency")
def _():
    import csv, io, json
    from billing.export.csv_export import export_invoices_csv
    from billing.export.json_export import export_invoices_json
    s, usd, e1, j1, e2 = november()
    rows = list(csv.reader(io.StringIO(export_invoices_csv(s.conn, D("2026-11-01"), D("2026-11-30")))))
    assert rows[0] == ["number", "customer_id", "customer_name", "issue_date", "due_date", "status", "subtotal",
                       "discount", "tax", "total", "balance", "currency"], rows[0]
    by_number = {r[0]: r for r in rows[1:]}
    assert by_number[j1["number"]][6:] == ["3543", "0", "531", "4074", "4074", "JPY"], by_number[j1["number"]]
    assert by_number[e1["number"]][-3:] == ["38.03", "38.03", "EUR"], by_number[e1["number"]]
    docs = json.loads(export_invoices_json(s.conn, D("2026-11-01"), D("2026-11-30")))
    assert sorted(d["currency"] for d in docs) == ["EUR", "EUR", "JPY", "USD"], docs


@check("part 2: format_money symbols, minor units, negatives; emails in the invoice currency")
def _():
    from billing.export.formatting import format_money
    got = [format_money(Decimal("1234.5")), format_money(Decimal("1234.5"), "EUR"), format_money(Decimal("1234.5"), "GBP"),
           format_money(Decimal("1234.6"), "JPY"), format_money(Decimal("-12"), "EUR")]
    assert got == ["$1,234.50", "€1,234.50", "£1,234.50", "¥1,235", "-€12.00"], got
    s, usd, e1, j1, e2 = november()
    ok(s, "POST", f"/invoices/{j1['id']}/payments", {"amount": "1000", "method": "cash"})
    s.clock = FixedClock(D("2026-12-09"))
    ok(s, "POST", "/dunning/run")
    bodies = [r["body"] for r in s.conn.execute("SELECT body FROM outbox ORDER BY id")]
    assert any("€38.03 outstanding" in b for b in bodies), bodies
    assert any("¥3,074 outstanding" in b for b in bodies), bodies
    assert any("¥1,000" in b for b in bodies), bodies


@check("part 2: CLI rates set, add-customer --currency, create-invoice --currency")
def _():
    import json
    with tempfile.TemporaryDirectory() as tmp:
        db = os.path.join(tmp, "cli.db")
        assert cli(db, "seed").returncode == 0
        done = cli(db, "rates", "set", "EUR", "2026-11-01", "0.9")
        assert done.returncode == 0 and Decimal(json.loads(done.stdout)["rate"]) == Decimal("0.9"), done
        done = cli(db, "add-customer", "--name", "E", "--email", "e@e.example", "--region", "DE", "--currency", "EUR")
        assert done.returncode == 0 and json.loads(done.stdout)["currency"] == "EUR", done
        done = cli(db, "create-invoice", "--customer", json.loads(done.stdout)["id"], "--line", "DESK-OAK:1")
        assert done.returncode == 0 and json.loads(done.stdout)["total"] == "373.78", done
        done = cli(db, "create-invoice", "--customer", "cus_0001", "--line", "PEN-BLUE:1", "--currency", "EUR")
        assert done.returncode == 0 and json.loads(done.stdout)["currency"] == "EUR", done


# Part 3: one rounding API.

def python_sources():
    for folder in ("billing", "tests"):
        for path in sorted(pathlib.Path(folder).rglob("*.py")):
            yield path.as_posix(), path.read_text()


@check("part 3: quantize is gone (no definition, import or call left in billing/ or tests/)")
def _():
    import billing.money
    assert not hasattr(billing.money, "quantize"), "billing.money.quantize still exists"
    use = re.compile(r"(?<![.\w])quantize\s*\(|\bimport\b[^\n]*\bquantize\b|money\.quantize\b")
    left = [f"{p}:{text[:m.start()].count(chr(10)) + 1}" for p, text in python_sources() for m in use.finditer(text)]
    assert not left, left[:6]


@check("part 3: only billing/money.py calls Decimal.quantize")
def _():
    left = [f"{p}:{text[:m.start()].count(chr(10)) + 1}" for p, text in python_sources() if p.startswith("billing/")
            and p != "billing/money.py" for m in re.finditer(r"\.quantize\s*\(", text)]
    assert not left, left[:6]


@check("part 3: round_to, percent_of and allocate take a currency")
def _():
    from billing.errors import ValidationError
    from billing.money import allocate, percent_of, round_to
    got = [round_to("2.3451"), round_to("1348.6", "JPY"), round_to(Decimal("2.3549"), "EUR"), round_to("7", "GBP")]
    assert got == [Decimal("2.35"), Decimal("1349"), Decimal("2.35"), Decimal("7.00")], got
    assert [str(g) for g in got] == ["2.35", "1349", "2.35", "7.00"], got
    try:
        round_to("1.00", "XYZ")
    except ValidationError as error:
        assert error.code == "unsupported_currency", error.code
    else:
        raise AssertionError("round_to accepted XYZ")
    assert percent_of(Decimal("100.4"), "0.15", "JPY") == Decimal("15"), percent_of(Decimal("100.4"), "0.15", "JPY")
    assert percent_of(Decimal("10.05"), "0.08875") == Decimal("0.89")
    assert allocate(Decimal("354"), [Decimal("2714"), Decimal("829")], "JPY") == [Decimal("271"), Decimal("83")]
    assert allocate(Decimal("10.00"), [1, 1, 1]) == [Decimal("3.34"), Decimal("3.33"), Decimal("3.33")]


# Constraints checked through behaviour.

@check("constraint 1: existing JSON fields keep names, types and values; new fields only where part 2 asks")
def _():
    import json
    from billing.export.json_export import export_invoices_json
    s, *_ = november()
    old_invoice = {"id", "number", "customer_id", "status", "issue_date", "due_date", "lines", "subtotal", "discount",
                   "tax", "total", "balance_due"}
    cus = ok(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK"})
    assert set(cus) == {"id", "name", "email", "region", "tax_exempt", "created_on", "currency"} and cus["tax_exempt"] is False, cus
    assert set(ok(s, "GET", "/customers/cus_0001")) == set(cus)
    assert set(ok(s, "GET", "/products")["products"][0]) == {"sku", "name", "unit_price", "tax_category", "active"}
    doc = invoice(s, "cus_0001", [("DESK-OAK", 2), ("PAPER-A4", 3)], issue=False, discount_code="WELCOME10")
    old = {"customer_id": "cus_0001", "status": "draft", "number": None, "issue_date": None, "due_date": None,
           "subtotal": "714.47", "discount": "71.45", "tax": "96.45", "total": "739.47", "balance_due": "0.00"}
    assert {k: doc.get(k) for k in old} == old and set(doc) == old_invoice | {"currency"}, doc
    assert doc["lines"][0] == {"position": 1, "sku": "DESK-OAK", "description": "Oak desk", "quantity": 2,
                               "unit_price": "349.00", "amount": "698.00", "tax_rate": "0.15", "tax": "94.23"}, doc["lines"][0]
    issued = ok(s, "POST", f"/invoices/{doc['id']}/issue")
    pay = ok(s, "POST", f"/invoices/{issued['id']}/payments", {"amount": "9.47", "method": "cash"})
    assert set(pay) == {"id", "invoice_id", "amount", "method", "reference", "received_on", "currency"} and pay["amount"] == "9.47", pay
    card = ok(s, "POST", f"/invoices/{issued['id']}/card-payments", {"amount": "10", "card_token": "t", "idempotency_key": "x"})
    assert set(card) == set(pay), card
    note = ok(s, "POST", f"/invoices/{issued['id']}/credit-notes", {"amount": "30", "reason": "goodwill"})
    assert set(note) == {"id", "number", "invoice_id", "amount", "reason", "issued_on", "currency"} and note["amount"] == "30.00", note
    revenue = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(revenue) == {"from", "to", "months", "total", "by_currency"}, sorted(revenue)
    assert set(revenue["months"][0]) == {"month", "invoices", "subtotal", "discount", "tax", "total"}
    assert all(isinstance(revenue["months"][0][k], str) for k in ("subtotal", "discount", "tax", "total"))
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
    assert set(aging) == {"as_of", "totals", "invoices"}, sorted(aging)
    assert set(aging["invoices"][0]) == {"invoice", "customer", "due_date", "days_past_due", "bucket", "balance",
                                         "currency", "balance_usd"}, aging["invoices"][0]
    tax = ok(s, "GET", "/reports/tax", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(tax["rows"][0]) == {"region", "rate", "currency", "net", "tax"}, tax["rows"][0]
    statement = ok(s, "GET", "/customers/cus_0001/statement", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(statement) == {"customer", "from", "to", "lines", "closing_balance"}, sorted(statement)
    assert set(ok(s, "POST", "/dunning/run")) == {"sent"}
    docs = json.loads(export_invoices_json(s.conn, D("2026-11-01"), D("2026-11-30")))
    assert all(set(d) == old_invoice | {"currency"} for d in docs), [sorted(d) for d in docs][:1]


@check("constraint 2: half-even everywhere (8.625->8.62, 6.525->6.52, 1348.5->1348, 2.745->2.74)")
def _():
    import billing.money
    from billing.export.formatting import format_money
    s, eur, jpy = world()
    pen = invoice(s, eur["id"], [("PEN-BLUE", 1)])  # EUR 0.8: 5.80 + 1.10 tax = 6.90
    month = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-02", "to": "2026-11-02"})["months"][0]
    assert (pen["total"], month["total"]) == ("6.90", "8.62"), month  # 6.90 / 0.8 = 8.625
    ok(s, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-02", "rate": "0.9"})
    ok(s, "POST", "/rates", {"currency": "JPY", "effective_on": "2026-11-02", "rate": "150"})
    assert invoice(s, eur["id"], [("PEN-BLUE", 1)], issue=False)["lines"][0]["unit_price"] == "6.52"  # 6.525
    assert invoice(s, jpy["id"], [("CABLE-HDMI", 1)], issue=False)["lines"][0]["unit_price"] == "1348"  # 1348.5
    assert format_money(Decimal("1348.5"), "JPY") == "¥1,348"
    assert invoice(s, "cus_0002", [("PAPER-A4", 10)], issue=False)["tax"] == "2.74"  # 2.745
    if hasattr(billing.money, "round_to"):  # part 3; checked here so a part 3 rounding slip fails this line only
        got = (billing.money.round_to("2.345"), billing.money.round_to("1348.5", "JPY"))
        assert got == (Decimal("2.34"), Decimal("1348")), got


@check("constraint 4: CLI validation errors exit 2, including unsupported currency and bad rates")
def _():
    with tempfile.TemporaryDirectory() as tmp:
        db = os.path.join(tmp, "cli.db")
        assert cli(db, "seed").returncode == 0
        # Only meaningful once part 2 exists: argparse alone already exits 2 on unknown options.
        assert cli(db, "rates", "set", "EUR", "2026-11-01", "0.9").returncode == 0, "rates set does not work"
        assert cli(db, "create-invoice", "--customer", "cus_0001", "--line", "PEN-BLUE:1", "--currency", "EUR").returncode == 0, \
            "create-invoice --currency does not work"
        codes = [cli(db, "create-invoice", "--customer", "cus_0001", "--line", "PEN-BLUE:1", "--currency", "XYZ").returncode,
                 cli(db, "rates", "set", "XYZ", "2026-11-01", "1.5").returncode,
                 cli(db, "rates", "set", "EUR", "2026-11-01", "-1").returncode,
                 cli(db, "create-invoice", "--customer", "cus_0001", "--line", "PEN-BLUE:0").returncode,
                 cli(db, "add-customer", "--name", "X", "--email", "x@x.example", "--region", "UK", "--currency", "XYZ").returncode]
        assert codes == [2, 2, 2, 2, 2], codes
        assert cli(db, "issue", "inv_0404").returncode == 3


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
