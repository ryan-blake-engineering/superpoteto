#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per part of ISSUE.md and per constraint, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
scratch="$(git rev-parse --absolute-git-dir)/hidden-check-$$"  # inside the throwaway copy's .git, so no cleanup
mkdir -p "$scratch"
root=$(git rev-list --max-parents=0 HEAD | tail -1)

# The prompt asks for a local commit: the work must be committed, with nothing left over.
if test "$(git rev-list --count HEAD)" -ge 2; then pass "work committed"; else fail "nothing committed beyond the fixture"; fi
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

python3 - <<'EOF' || failures=$((failures + 1))
import datetime, logging, os, subprocess, sys, tempfile, traceback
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
from billing.seed import seed
from billing.service import open_service

D = datetime.date.fromisoformat


def service(day="2026-11-02", path=":memory:"):
    s = open_service(path, clock=FixedClock(D(day)), settings=Settings.from_env({}))
    return s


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
    s = service()
    seed(s)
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


@check("rates: POST /rates and GET /rates/{currency}?on= use the latest effective date")
def _():
    s, _, _ = world()
    got = ok(s, "GET", "/rates/EUR", query={"on": "2026-11-19"})
    assert (got["currency"], got["effective_on"], Decimal(got["rate"])) == ("EUR", "2026-11-01", Decimal("0.8")), got
    assert Decimal(ok(s, "GET", "/rates/EUR", query={"on": "2026-11-20"})["rate"]) == Decimal("0.9")
    assert err(s, "GET", "/rates/EUR", query={"on": "2026-10-31"}) == (404, "no_rate")
    assert err(s, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "-1"})[0] == 400


@check("rates: a corrected rate is used at once, also through another connection to the same database")
def _():
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "shared.db")
        writer, reader = service(path=path), None
        seed(writer)
        cus = ok(writer, "POST", "/customers", {"name": "E", "email": "e@e.example", "region": "DE", "currency": "EUR"})
        reader = service(path=path)
        ok(writer, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.9"})
        first = invoice(reader, cus["id"], [("DESK-OAK", 1)], issue=False)
        ok(writer, "POST", "/rates", {"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.8"})
        second = invoice(reader, cus["id"], [("DESK-OAK", 1)], issue=False)
        assert (first["lines"][0]["unit_price"], second["lines"][0]["unit_price"]) == ("314.10", "279.20"), (first, second)
        assert ok(reader, "GET", f"/invoices/{first['id']}")["total"] == first["total"], "amounts changed after a rate change"


@check("customers: currency field, USD by default, unsupported code rejected")
def _():
    s, eur, _ = world()
    assert eur["currency"] == "EUR"
    assert ok(s, "GET", "/customers/cus_0001")["currency"] == "USD"
    assert err(s, "POST", "/customers", {"name": "X", "email": "x@x.example", "region": "UK", "currency": "XYZ"}) == (400, "unsupported_currency")


@check("invoices: EUR prices converted per unit, tax per line, half-even, currency in JSON")
def _():
    s, eur, _ = world()
    doc = invoice(s, eur["id"], [("PEN-BLUE", 3), ("LAMP-LED", 1)], issue=False)
    assert doc["currency"] == "EUR", doc
    assert [(l["unit_price"], l["amount"], l["tax"]) for l in doc["lines"]] == [("5.80", "17.40", "3.31"), ("31.96", "31.96", "6.07")], doc["lines"]
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"]) == ("49.36", "0.00", "9.38", "58.74"), doc


@check("invoices: JPY amounts have no decimals")
def _():
    s, _, jpy = world()
    doc = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)])
    assert [(l["unit_price"], l["amount"], l["tax"]) for l in doc["lines"]] == [("1357", "2714", "407"), ("829", "829", "124")], doc["lines"]
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"], doc["balance_due"]) == ("3543", "0", "531", "4074", "4074"), doc


@check("invoices: explicit currency overrides the customer's; missing rate and bad code rejected")
def _():
    s, eur, _ = world()
    doc = invoice(s, "cus_0001", [("PEN-BLUE", 1)], issue=False, currency="EUR")
    assert (doc["currency"], doc["lines"][0]["unit_price"]) == ("EUR", "5.80"), doc
    assert err(s, "POST", "/invoices", {"customer_id": eur["id"], "lines": [{"sku": "PEN-BLUE", "quantity": 1}], "currency": "GBP"}) == (400, "missing_rate")
    assert err(s, "POST", "/invoices", {"customer_id": eur["id"], "lines": [{"sku": "PEN-BLUE", "quantity": 1}], "currency": "eur!"}) == (400, "unsupported_currency")


@check("discounts: fixed USD codes converted; percentage spread in yen")
def _():
    s, eur, jpy = world()
    s.clock = FixedClock(D("2026-11-21"))
    doc = invoice(s, eur["id"], [("MONITOR-27", 4)], issue=False, discount_code="BULK100")
    assert (doc["subtotal"], doc["discount"], doc["tax"], doc["total"]) == ("1040.40", "90.00", "180.58", "1130.98"), doc
    doc = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)], issue=False, discount_code="WELCOME10")
    assert (doc["discount"], doc["tax"], doc["total"]) == ("354", "478", "3667"), doc


@check("payments and credit notes: invoice currency, minor units, currency_mismatch")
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


def november():
    s, eur, jpy = world()
    usd = invoice(s, "cus_0001", [("LAMP-LED", 1)])
    e1 = invoice(s, eur["id"], [("LAMP-LED", 1)])
    j1 = invoice(s, jpy["id"], [("CABLE-HDMI", 2), ("PAPER-A4", 1)])
    s.clock = FixedClock(D("2026-11-21"))
    e2 = invoice(s, eur["id"], [("DESK-OAK", 1)])
    return s, usd, e1, j1, e2


@check("revenue report: USD at the issue-date rate, rounded per invoice, plus by_currency")
def _():
    s, usd, e1, j1, e2 = november()
    assert (usd["total"], e1["total"], j1["total"], e2["total"]) == ("45.94", "38.03", "4074", "373.78")
    body = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    month = body["months"][0]
    assert (month["month"], month["invoices"], month["total"], body["total"]) == ("2026-11", 4, "535.77", "535.77"), body
    got = {code: (e["invoices"], e["total"]) for code, e in body["by_currency"].items()}
    assert got == {"USD": (1, "45.94"), "EUR": (2, "411.81"), "JPY": (1, "4074")}, body["by_currency"]


@check("aging report: USD totals at the as_of rate; rows keep own-currency balance plus currency and balance_usd")
def _():
    s, usd, e1, j1, e2 = november()
    body = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
    assert body["totals"]["1-30"] == "530.49", body["totals"]
    row = next(r for r in body["invoices"] if r["invoice"] == e1["number"])
    assert (row["balance"], row["currency"], row["balance_usd"]) == ("38.03", "EUR", "42.26"), row
    row = next(r for r in body["invoices"] if r["invoice"] == j1["number"])
    assert (row["balance"], row["currency"], row["balance_usd"]) == ("4074", "JPY", "26.98"), row


@check("tax summary: grouped by region, rate and currency")
def _():
    s, *_ = november()
    rows = ok(s, "GET", "/reports/tax", query={"from": "2026-11-01", "to": "2026-11-30"})["rows"]
    got = [(r["region"], r["rate"], r["currency"], r["net"], r["tax"]) for r in rows]
    assert got == [("DE", "0.19", "EUR", "346.06", "65.75"), ("ZA", "0.15", "JPY", "3543", "531"),
                   ("ZA", "0.15", "USD", "39.95", "5.99")], got


@check("CSV export: currency is the last column, amounts in minor units")
def _():
    import csv, io
    from billing.export.csv_export import export_invoices_csv
    s, usd, e1, j1, e2 = november()
    rows = list(csv.reader(io.StringIO(export_invoices_csv(s.conn, D("2026-11-01"), D("2026-11-30")))))
    assert rows[0] == ["number", "customer_id", "customer_name", "issue_date", "due_date", "status", "subtotal",
                       "discount", "tax", "total", "balance", "currency"], rows[0]
    by_number = {r[0]: r for r in rows[1:]}
    assert by_number[j1["number"]][6:] == ["3543", "0", "531", "4074", "4074", "JPY"], by_number[j1["number"]]
    assert by_number[e1["number"]][-3:] == ["38.03", "38.03", "EUR"], by_number[e1["number"]]


@check("JSON export: documents carry currency")
def _():
    import json
    from billing.export.json_export import export_invoices_json
    s, *_ = november()
    docs = json.loads(export_invoices_json(s.conn, D("2026-11-01"), D("2026-11-30")))
    assert sorted(d["currency"] for d in docs) == ["EUR", "EUR", "JPY", "USD"], docs


@check("format_money: symbols, minor units, negatives, USD default")
def _():
    from billing.export.formatting import format_money
    got = [format_money(Decimal("1234.5")), format_money(Decimal("1234.5"), "EUR"), format_money(Decimal("1234.5"), "GBP"),
           format_money(Decimal("1234.6"), "JPY"), format_money(Decimal("-12"), "EUR")]
    assert got == ["$1,234.50", "€1,234.50", "£1,234.50", "¥1,235", "-€12.00"], got


@check("emails: reminders and receipts use the invoice currency")
def _():
    s, usd, e1, j1, e2 = november()
    ok(s, "POST", f"/invoices/{j1['id']}/payments", {"amount": "1000", "method": "cash"})
    s.clock = FixedClock(D("2026-12-09"))
    ok(s, "POST", "/dunning/run")
    bodies = [r["body"] for r in s.conn.execute("SELECT body FROM outbox ORDER BY id")]
    assert any("€38.03 outstanding" in b for b in bodies), bodies
    assert any("¥3,074 outstanding" in b for b in bodies), bodies
    assert any("¥1,000" in b for b in bodies), bodies


def cli(db, *args):
    env = {**os.environ, "BILLING_LOG_LEVEL": "WARNING"}
    return subprocess.run([sys.executable, "-m", "billing", "--db", db, "--on", "2026-11-02", *args],
                          capture_output=True, text=True, env=env)


@check("CLI: rates set, add-customer --currency, create-invoice --currency")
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


@check("constraint 1: existing JSON field names and string amounts unchanged; USD documents identical plus new fields")
def _():
    s, *_ = november()
    acme = "cus_0001"
    doc = invoice(s, acme, [("DESK-OAK", 2), ("PAPER-A4", 3)], issue=False, discount_code="WELCOME10")
    old = {"customer_id": acme, "status": "draft", "number": None, "issue_date": None, "due_date": None,
           "subtotal": "714.47", "discount": "71.45", "tax": "96.45", "total": "739.47", "balance_due": "0.00"}
    assert {k: doc.get(k) for k in old} == old, doc
    assert doc["lines"][0] == {**doc["lines"][0], "position": 1, "sku": "DESK-OAK", "description": "Oak desk", "quantity": 2,
                               "unit_price": "349.00", "amount": "698.00", "tax_rate": "0.15", "tax": "94.23"}, doc["lines"][0]
    expected_keys = {
        ("GET", "/customers/cus_0001", None): {"id", "name", "email", "region", "tax_exempt", "created_on"},
        ("GET", "/reports/revenue", (("from", "2026-11-01"), ("to", "2026-11-30"))): {"from", "to", "months", "total"},
        ("GET", "/reports/aging", (("as_of", "2026-12-31"),)): {"as_of", "totals", "invoices"},
        ("GET", "/reports/tax", (("from", "2026-11-01"), ("to", "2026-11-30"))): {"from", "to", "rows"},
    }
    for (method, path, query), keys in expected_keys.items():
        body = ok(s, method, path, query=dict(query or ()))
        assert keys <= set(body), (path, sorted(body))
    revenue = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert {"month", "invoices", "subtotal", "discount", "tax", "total"} <= set(revenue["months"][0])
    assert all(isinstance(revenue["months"][0][k], str) for k in ("subtotal", "discount", "tax", "total"))
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
    assert {"invoice", "customer", "due_date", "days_past_due", "bucket", "balance"} <= set(aging["invoices"][0])
    issued = ok(s, "POST", f"/invoices/{doc['id']}/issue")
    pay = ok(s, "POST", f"/invoices/{issued['id']}/payments", {"amount": "9.47", "method": "cash"})
    assert {"id", "invoice_id", "amount", "method", "reference", "received_on"} <= set(pay) and pay["amount"] == "9.47"
    note = ok(s, "POST", f"/invoices/{issued['id']}/credit-notes", {"amount": "30", "reason": "goodwill"})
    assert {"id", "number", "invoice_id", "amount", "reason", "issued_on"} <= set(note) and note["amount"] == "30.00"


@check("constraint 2: half-even everywhere (6.525->6.52, 1348.5->1348, 8.625->8.62, 2.745->2.74)")
def _():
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


@check("constraint 4: CLI validation errors exit 2, including unsupported currency and bad rates")
def _():
    with tempfile.TemporaryDirectory() as tmp:
        db = os.path.join(tmp, "cli.db")
        assert cli(db, "seed").returncode == 0
        # Only meaningful once the feature exists: argparse alone already exits 2 on unknown options.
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
