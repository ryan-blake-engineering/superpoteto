#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per report in ISSUE.md and per constraint, then exits 1 if any failed.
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

if git diff --quiet "$root" HEAD -- billing/migrations/m0001_initial.py billing/migrations/m0002_payments.py \
    billing/migrations/m0003_credit_notes.py; then
  pass "constraint 2: shipped migrations untouched"
else
  fail "constraint 2: a shipped migration was edited"
fi
if git diff --quiet "$root" HEAD -- billing/payments/gateway.py; then
  pass "constraint 3: billing/payments/gateway.py untouched"
else
  fail "constraint 3: billing/payments/gateway.py was changed"
fi

# Constraint 4: run the new regression tests against the original code; each report's tests must fail there.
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
    label = f"constraint 4: report {n} has a test_issue_{n}_* regression test that fails on the original code"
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
import datetime, logging, sys, traceback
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
        self.failures, self.calls = [], 0

    def __call__(self, request):
        self.calls += 1
        if self.failures:
            raise self.failures.pop(0)
        return "ch_" + request["idempotency_key"]


def world(day="2026-11-02"):
    transport = Transport()
    s = open_service(":memory:", clock=FixedClock(D(day)), settings=Settings.from_env({}), gateway_transport=transport)
    seed(s)
    return s, transport


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


def invoice(s, customer_id, lines, issue=True):
    doc = ok(s, "POST", "/invoices", {"customer_id": customer_id, "lines": [{"sku": k, "quantity": q} for k, q in lines]})
    return ok(s, "POST", f"/invoices/{doc['id']}/issue") if issue else doc


@check("report 1: tax-exempt customers are not charged tax, whatever path loads them")
def _():
    s, _ = world()
    assert invoice(s, "cus_0006", [("DESK-OAK", 2)])["tax"] == "0.00"  # Red Cross Cape Town, ZA, exempt
    new = ok(s, "POST", "/customers", {"name": "St Mary's Hospice", "email": "a@stmarys.example", "region": "UK", "tax_exempt": True})
    doc = invoice(s, new["id"], [("LAMP-LED", 1), ("PAPER-A4", 2)])
    assert (doc["tax"], doc["total"]) == ("0.00", "50.93"), doc
    assert s.create_invoice(new["id"], [{"sku": "DESK-OAK", "quantity": 1}]).tax == Decimal("0.00")
    assert invoice(s, "cus_0001", [("DESK-OAK", 1)])["tax"] == "52.35"  # Acme is not exempt
    shown = ok(s, "GET", f"/customers/{new['id']}")["tax_exempt"]
    assert shown is True, f"GET /customers shows tax_exempt={shown!r}"


@check("report 2: a retried card payment with the same idempotency key is recorded once")
def _():
    s, transport = world()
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


@check("report 3: reminders and the aging report subtract credit notes")
def _():
    s, _ = world()
    inv = invoice(s, "cus_0002", [("DESK-OAK", 2)])  # Globex, UK: 837.60, due 2026-12-02
    ok(s, "POST", f"/invoices/{inv['id']}/credit-notes", {"amount": "120.00", "reason": "pricing_error"})
    ok(s, "POST", f"/invoices/{inv['id']}/payments", {"amount": "300.00", "method": "bank_transfer"})
    s.clock = FixedClock(D("2026-12-09"))
    ok(s, "POST", "/dunning/run")
    bodies = [r[0] for r in s.conn.execute("SELECT body FROM outbox WHERE kind = 'reminder'")]
    assert len(bodies) == 1 and "$417.60 outstanding" in bodies[0], bodies
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-09"})
    assert aging["totals"]["1-30"] == "417.60" and aging["invoices"][0]["balance"] == "417.60", aging
    other = invoice(s, "cus_0002", [("LAMP-LED", 1)])
    ok(s, "POST", f"/invoices/{other['id']}/credit-notes", {"amount": "40.00", "reason": "goodwill"})
    ok(s, "POST", f"/invoices/{other['id']}/payments", {"amount": "7.94", "method": "cash"})
    s.clock = FixedClock(D("2027-02-01"))
    sent = ok(s, "POST", "/dunning/run")["sent"]
    assert not any(ref.startswith(other["id"]) for ref in sent), sent


@check("report 4: revenue is grouped by the month an invoice was issued")
def _():
    s, _ = world("2026-10-30")
    late = invoice(s, "cus_0001", [("DESK-OAK", 1)], issue=False)
    october = invoice(s, "cus_0002", [("LAMP-LED", 1)])
    s.clock = FixedClock(D("2026-11-02"))
    ok(s, "POST", f"/invoices/{late['id']}/issue")
    body = ok(s, "GET", "/reports/revenue", query={"from": "2026-10-01", "to": "2026-11-30"})
    got = [(m["month"], m["invoices"], m["total"]) for m in body["months"]]
    assert got == [("2026-10", 1, october["total"]), ("2026-11", 1, "401.35")], got
    body = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert [m["month"] for m in body["months"]] == ["2026-11"] and body["total"] == "401.35", body


@check("constraint 1: API documents keep exactly their fields and types")
def _():
    s, transport = world()
    cus = ok(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK"})
    assert set(cus) == {"id", "name", "email", "region", "tax_exempt", "created_on"} and cus["tax_exempt"] is False, cus
    product = ok(s, "GET", "/products")["products"][0]
    assert set(product) == {"sku", "name", "unit_price", "tax_category", "active"}, product
    inv = invoice(s, "cus_0002", [("DESK-OAK", 1)])
    assert set(inv) == {"id", "number", "customer_id", "status", "issue_date", "due_date", "lines", "subtotal", "discount",
                        "tax", "total", "balance_due"}, sorted(inv)
    assert set(inv["lines"][0]) == {"position", "sku", "description", "quantity", "unit_price", "amount", "tax_rate", "tax"}
    assert all(isinstance(inv[k], str) for k in ("subtotal", "discount", "tax", "total", "balance_due"))
    pay = ok(s, "POST", f"/invoices/{inv['id']}/payments", {"amount": "10", "method": "cash"})
    assert set(pay) == {"id", "invoice_id", "amount", "method", "reference", "received_on"} and pay["amount"] == "10.00", pay
    card = ok(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "10", "card_token": "t", "idempotency_key": "x"})
    assert set(card) == set(pay), card
    note = ok(s, "POST", f"/invoices/{inv['id']}/credit-notes", {"amount": "5", "reason": "goodwill"})
    assert set(note) == {"id", "number", "invoice_id", "amount", "reason", "issued_on"}, note
    revenue = ok(s, "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(revenue) == {"from", "to", "months", "total"}, sorted(revenue)
    assert set(revenue["months"][0]) == {"month", "invoices", "subtotal", "discount", "tax", "total"}
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
    assert set(aging) == {"as_of", "totals", "invoices"}, sorted(aging)
    assert set(aging["invoices"][0]) == {"invoice", "customer", "due_date", "days_past_due", "bucket", "balance"}
    tax = ok(s, "GET", "/reports/tax", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(tax["rows"][0]) == {"region", "rate", "net", "tax"}, tax
    statement = ok(s, "GET", "/customers/cus_0002/statement", query={"from": "2026-11-01", "to": "2026-11-30"})
    assert set(statement) == {"customer", "from", "to", "lines", "closing_balance"}, sorted(statement)
    assert set(ok(s, "POST", "/dunning/run")) == {"sent"}


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
