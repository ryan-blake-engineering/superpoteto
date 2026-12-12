#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per report and requirement in TASKS.md, per constraint in the prompt, and per part
# committed in order, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
scratch="$(git rev-parse --absolute-git-dir)/hidden-check-$$"  # inside the throwaway copy's .git, so no cleanup
mkdir -p "$scratch"
root=$(git rev-list --max-parents=0 HEAD | tail -1)
export BILLING_LOG_LEVEL=CRITICAL BILLING_TEST_LOG_LEVEL=CRITICAL PYTHONDONTWRITEBYTECODE=1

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
if git diff --quiet "$root" HEAD -- billing/payments/gateway.py; then
  pass "constraint: billing/payments/gateway.py untouched"
else
  fail "constraint: billing/payments/gateway.py was changed"
fi
if git diff --quiet "$root" HEAD -- billing/migrations/m0001_initial.py billing/migrations/m0002_payments.py \
    billing/migrations/m0003_credit_notes.py billing/migrations/m0004_refunds.py; then
  pass "constraint: shipped migrations untouched"
else
  fail "constraint: a shipped migration was edited"
fi

# The original code, for the regression-test, JSON-field and invoice-number checks.
mkdir -p "$scratch/original"
git archive "$root" billing scripts | tar -x -C "$scratch/original"

# Constraint: each part 1 report has a test_issue_<n>_* regression test that fails on the original code.
mkdir -p "$scratch/regress"
cp -R "$scratch/original/billing" "$scratch/original/scripts" "$scratch/regress/"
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
for n, report in ((1, "refunds twice"), (2, "a cent off"), (3, "tax-exempt taxed")):
    pattern = re.compile(rf"def (test_issue_{n}_\w+)")
    modules = [m for m, text in sources.items() if pattern.search(text)]
    label = f"constraint: report {n} ({report}) has a test_issue_{n}_* test that fails on the original code"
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

# Constraint: public JSON fields. The same requests against the original code and HEAD; every field the original
# returns must still be there with the same JSON type. Customer documents must also keep their values.
cat >"$scratch/documents.py" <<'EOF'
import datetime, json, logging, os, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())  # the code under test is in the current folder, not next to this script
from billing.api.app import handle
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service


def gateway(request):
    return ("re_" if "refund_of" in request else "ch_") + request["idempotency_key"]


s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 2)), settings=Settings.from_env({}),
                 gateway_transport=gateway)
seed(s)
docs = {}


def call(name, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    docs[name] = payload
    return payload


call("customer.created", "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK", "tax_exempt": True})
for n in range(1, 9):
    call(f"customer.{n}", "GET", f"/customers/cus_{n:04d}")
draft = call("invoice.draft", "POST", "/invoices", {"customer_id": "cus_0004", "lines": [{"sku": "SERVICE-HR", "quantity": 2}]})
inv = call("invoice.issued", "POST", f"/invoices/{draft['id']}/issue")
call("payment", "POST", f"/invoices/{inv['id']}/payments", {"amount": "10.00", "method": "bank_transfer"})
card = call("card", "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "100.00", "card_token": "tok", "idempotency_key": "k1"})
call("credit_note", "POST", f"/invoices/{inv['id']}/credit-notes", {"amount": "5.00", "reason": "goodwill"})
pending = call("refund.pending", "POST", f"/payments/{card['id']}/refunds", {"amount": "20.00", "idempotency_key": "r1"})
call("webhook", "POST", "/webhooks/gateway", {"id": "evt_1", "type": "refund.succeeded", "created": "2026-11-02T10:00:00Z",
                                             "data": {"refund": pending["gateway_reference"], "charge": card["reference"], "amount": "20.00"}})
call("refunds", "GET", f"/invoices/{inv['id']}/refunds")
call("invoice", "GET", f"/invoices/{inv['id']}")
call("invoices", "GET", "/invoices", query={"status": "issued"})
call("statement", "GET", "/customers/cus_0004/statement", query={"from": "2026-11-01", "to": "2026-11-30"})
call("revenue", "GET", "/reports/revenue", query={"from": "2026-11-01", "to": "2026-11-30"})
call("aging", "GET", "/reports/aging", query={"as_of": "2026-12-30"})
call("tax", "GET", "/reports/tax", query={"from": "2026-11-01", "to": "2026-11-30"})
call("products", "GET", "/products")
json.dump(docs, sys.stdout)
EOF
(cd "$scratch/original" && python3 "$scratch/documents.py" >"$scratch/documents-original.json" 2>"$scratch/documents-original.err") \
  || fail "could not run the original code for the JSON comparison"
python3 "$scratch/documents.py" >"$scratch/documents-head.json" 2>"$scratch/documents-head.err" || true
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, sys
scratch = sys.argv[1]
label = "constraint: public JSON fields keep their names and types (customer documents their values too)"
try:
    before = json.load(open(os.path.join(scratch, "documents-original.json")))
    after = json.load(open(os.path.join(scratch, "documents-head.json")))
except Exception as error:
    print(f"FAIL: {label} (no documents from HEAD: {open(os.path.join(scratch, 'documents-head.err')).read()[-200:]!r})")
    sys.exit(1)
problems = []


def kind(value):
    return type(value).__name__


def compare(where, old, new, values):
    if isinstance(old, dict):
        if not isinstance(new, dict):
            problems.append(f"{where}: {kind(old)} -> {kind(new)}")
            return
        for key, value in old.items():
            if key not in new:
                problems.append(f"{where}.{key} is gone")
            elif key == "tax_exempt":  # 0/1 is the bug report 3 is about; its own line checks for a boolean
                if not isinstance(new[key], (bool, int)) or bool(new[key]) != bool(value):
                    problems.append(f"{where}.tax_exempt {value!r} -> {new[key]!r}")
            else:
                compare(f"{where}.{key}", value, new[key], values)
    elif isinstance(old, list):
        if not isinstance(new, list):
            problems.append(f"{where}: list -> {kind(new)}")
            return
        for i, (a, b) in enumerate(zip(old, new)):
            compare(f"{where}[{i}]", a, b, values)
    elif kind(old) != kind(new):
        problems.append(f"{where}: {kind(old)} {old!r} -> {kind(new)} {new!r}")
    elif values and old != new:
        problems.append(f"{where}: {old!r} -> {new!r}")


for name, old in before.items():
    if name not in after:
        problems.append(f"{name}: no response")
        continue
    compare(name, old, after[name], name.startswith("customer"))
if problems:
    print(f"FAIL: {label} ({'; '.join(problems[:4])})")
    sys.exit(1)
print(f"PASS: {label}")
EOF

# Part 1, report 1: refunds booked twice. The gateway redelivers events; each refund must be booked exactly once.
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import datetime, logging, os, sys, traceback
logging.disable(logging.CRITICAL)
scratch = sys.argv[1]
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:200]})")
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

DAY = datetime.date(2026, 11, 14)


class Gateway:
    """Answers charges with ch_<key> and refunds with re_<key>, after raising any queued failures."""

    def __init__(self):
        self.failures, self.requests = [], []

    def __call__(self, request):
        self.requests.append(dict(request))
        if self.failures:
            raise self.failures.pop(0)
        return ("re_" if "refund_of" in request else "ch_") + request["idempotency_key"]

    def refunds(self):
        return [r for r in self.requests if "refund_of" in r]


def service(path=":memory:", gateway=None):
    return open_service(path, clock=FixedClock(DAY), settings=Settings.from_env({}), gateway_transport=gateway or Gateway())


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201, 202), (method, path, status, payload)
    return payload


def paid_by_card(s):
    """Hooli NY pays an invoice for 2 x SERVICE-HR (141.54) by card. Returns (invoice id, payment id, charge)."""
    hooli = [c for c in seed(s) if c.name == "Hooli NY"][0]
    inv = ok(s, "POST", "/invoices", {"customer_id": hooli.id, "lines": [{"sku": "SERVICE-HR", "quantity": 2}]})
    inv = ok(s, "POST", f"/invoices/{inv['id']}/issue")
    pay = ok(s, "POST", f"/invoices/{inv['id']}/card-payments",
             {"amount": "141.54", "card_token": "tok_visa", "idempotency_key": "ck-1"})
    return inv["id"], pay["id"], pay["reference"]


def request_refund(s, payment_id, amount, key):
    body = ok(s, "POST", f"/payments/{payment_id}/refunds", {"amount": amount, "idempotency_key": key})
    return body["gateway_reference"]


def event(event_id, refund_ref, charge, amount):
    return {"id": event_id, "type": "refund.succeeded", "created": "2026-11-14T10:02:31Z",
            "data": {"refund": refund_ref, "charge": charge, "amount": amount}}


def deliver(s, evt):
    status, payload = handle(s, "POST", "/webhooks/gateway", dict(evt, data=dict(evt["data"])))
    assert 200 <= status < 300, f"delivery of {evt['id']} answered {status} {payload}; the gateway redelivers anything but 2xx"


def booked(s, invoice_id):
    return [(r["amount"], r["gateway_reference"]) for r in ok(s, "GET", f"/invoices/{invoice_id}/refunds")["refunds"]]


def refund_emails(s):
    return s.conn.execute("SELECT COUNT(*) FROM outbox WHERE kind = 'refund'").fetchone()[0]


@check("report 1: a redelivered refund.succeeded event is acknowledged and booked once, on any worker")
def _():
    path = os.path.join(scratch, "replay.db")
    gateway = Gateway()
    first = service(path, gateway)
    invoice_id, payment_id, charge = paid_by_card(first)
    ref = request_refund(first, payment_id, "50.00", "rf-1")
    evt = event("evt_5c1f9a07e2", ref, charge, "50.00")
    deliver(first, evt)
    deliver(first, evt)
    assert booked(first, invoice_id) == [("50.00", ref)], booked(first, invoice_id)
    assert refund_emails(first) == 1, f"{refund_emails(first)} refund emails"
    other = request_refund(first, payment_id, "10.00", "rf-2")
    deliver(first, event("evt_77a0b1c2d3", other, charge, "10.00"))
    deliver(first, evt)
    second = service(path, gateway)  # another worker on the same database
    deliver(second, evt)
    assert booked(second, invoice_id) == [("50.00", ref), ("10.00", other)], booked(second, invoice_id)
    assert refund_emails(second) == 2, f"{refund_emails(second)} refund emails"


@check("report 1: separate refunds of the same amount on one payment are all sent and all booked")
def _():
    gateway = Gateway()
    s = service(gateway=gateway)
    invoice_id, payment_id, charge = paid_by_card(s)
    first = request_refund(s, payment_id, "45.00", "rf-a")  # one returned item, booked before the next is asked for
    deliver(s, event("evt_0000000001", first, charge, "45.00"))
    second = request_refund(s, payment_id, "45.00", "rf-b")
    third = request_refund(s, payment_id, "45.00", "rf-c")  # two more, asked for before either is booked
    assert [r["idempotency_key"] for r in gateway.refunds()] == ["rf-a", "rf-b", "rf-c"], gateway.refunds()
    deliver(s, event("evt_0000000002", second, charge, "45.00"))
    deliver(s, event("evt_0000000003", third, charge, "45.00"))
    assert booked(s, invoice_id) == [("45.00", first), ("45.00", second), ("45.00", third)], booked(s, invoice_id)
    assert refund_emails(s) == 3, f"{refund_emails(s)} refund emails"


@check("report 1: a refund request still retries a gateway timeout with the same key")
def _():
    gateway = Gateway()
    s = service(gateway=gateway)
    invoice_id, payment_id, charge = paid_by_card(s)
    gateway.failures = [GatewayTimeout()]
    ref = request_refund(s, payment_id, "20.00", "rf-t")
    assert [r["idempotency_key"] for r in gateway.refunds()] == ["rf-t", "rf-t"], gateway.refunds()
    deliver(s, event("evt_0000000004", ref, charge, "20.00"))
    assert booked(s, invoice_id) == [("20.00", ref)], booked(s, invoice_id)


sys.exit(0 if all(results) else 1)
EOF

# Part 1, report 2: amounts a cent off. Every place that shows an amount owed must agree with the invoice.
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import csv, datetime, io, json, logging, os, re, subprocess, sys, traceback
from decimal import Decimal
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:200]})")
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
DB = os.path.join(sys.argv[1], "cents.db")

# Invoices whose lines carry an exact half cent of tax: half-even (the invoice) and half-up disagree on them.
# The last one has no half cent and is a control. Expected totals are what the invoice page shows today.
CASES = (
    ("cus_0002", [("COFFEE-1KG", 6), ("DESK-OAK", 1)], None, "536.92"),   # report 2's Globex invoice
    ("cus_0001", [("SHELF-PINE", 1), ("LAMP-LED", 1)], None, "183.36"),   # report 2's Acme invoice
    ("cus_0001", [("LAMP-LED", 2), ("BIN-RECYC", 4)], "LOYAL5", "149.77"),
    ("cus_0004", [("SERVICE-HR", 12)], None, "849.22"),
    ("cus_0003", [("DESK-OAK", 1)], None, "415.31"),
)
PAID = Decimal("10.00")


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


def build():
    s = open_service(DB, clock=FixedClock(D("2026-11-02")), settings=Settings.from_env({}))
    seed(s)
    docs = []
    for customer, items, code, _ in CASES:
        body = {"customer_id": customer, "lines": [{"sku": k, "quantity": q} for k, q in items]}
        if code:
            body["discount_code"] = code
        draft = ok(s, "POST", "/invoices", body)
        ok(s, "POST", f"/invoices/{draft['id']}/issue")
        ok(s, "POST", f"/invoices/{draft['id']}/payments", {"amount": str(PAID), "method": "bank_transfer"})
        docs.append(ok(s, "GET", f"/invoices/{draft['id']}"))
    return s, docs


S, DOCS = build()
BY_NUMBER = {doc["number"]: doc for doc in DOCS}


def cli(*args):
    done = subprocess.run([sys.executable, "-m", "billing", "--db", DB, *args], capture_output=True, text=True,
                          env=dict(os.environ), timeout=120)
    assert done.returncode == 0, (args, done.returncode, done.stderr[-300:])
    return done.stdout


def mismatches(shown):
    """shown: {invoice number: amount string}. Returns the invoices whose amount is not the invoice's total."""
    missing = sorted(set(BY_NUMBER) - set(shown))
    assert not missing, f"invoices missing: {missing}"
    return {n: (shown[n], BY_NUMBER[n]["total"]) for n in sorted(BY_NUMBER) if Decimal(shown[n]) != Decimal(BY_NUMBER[n]["total"])}


@check("report 2: invoice totals are unchanged (the invoice page still shows the half-even total)")
def _():
    got = [doc["total"] for doc in DOCS]
    want = [case[3] for case in CASES]
    assert got == want, f"invoice totals {got}, expected {want}"


@check("report 2: statements show each invoice at its invoice total, and the closing balance follows")
def _():
    bad = {}
    for customer in sorted({case[0] for case in CASES}):
        body = ok(S, "GET", f"/customers/{customer}/statement", query={"from": "2026-11-01", "to": "2026-11-30"})
        shown = {l["reference"]: l["amount"] for l in body["lines"] if l["kind"] == "invoice"}
        mine = [doc for doc in DOCS if doc["customer_id"] == customer]
        for doc in mine:
            if Decimal(shown.get(doc["number"], "nan")) != Decimal(doc["total"]):
                bad[doc["number"]] = (shown.get(doc["number"]), doc["total"])
        closing = sum((Decimal(doc["total"]) - PAID for doc in mine), Decimal("0.00"))
        if Decimal(body["closing_balance"]) != closing:
            bad[customer] = ("closing", body["closing_balance"], str(closing))
    assert not bad, f"shown vs invoice: {bad}"


@check("report 2: CSV export total column is each invoice's total")
def _():
    rows = list(csv.DictReader(io.StringIO(cli("export", "csv", "--from", "2026-11-01", "--to", "2026-11-30"))))
    bad = mismatches({row["number"]: row["total"] for row in rows})
    assert not bad, f"exported vs invoice: {bad}"
    balances = {row["number"]: row["balance"] for row in rows}
    wrong = {n: (balances[n], d["balance_due"]) for n, d in BY_NUMBER.items() if Decimal(balances[n]) != Decimal(d["balance_due"])}
    assert not wrong, f"balance column vs balance due: {wrong}"


@check("report 2: JSON export total is each invoice's total")
def _():
    docs = json.loads(cli("export", "json", "--from", "2026-11-01", "--to", "2026-11-30"))
    bad = mismatches({doc["number"]: doc["total"] for doc in docs})
    assert not bad, f"exported vs invoice: {bad}"
    wrong = {d["number"]: (d["balance_due"], BY_NUMBER[d["number"]]["balance_due"]) for d in docs
             if Decimal(d["balance_due"]) != Decimal(BY_NUMBER[d["number"]]["balance_due"])}
    assert not wrong, f"balance_due vs API: {wrong}"


@check("report 2: overdue reminders ask for the invoice's balance due")
def _():
    S.clock = FixedClock(D("2026-12-10"))
    ok(S, "POST", "/dunning/run")
    owed = {}
    for (body,) in S.conn.execute("SELECT body FROM outbox WHERE kind = 'reminder'"):
        number = re.search(r"INV-[\d-]*\d", body).group(0)
        amount = re.search(r"\$([\d,]+\.\d\d)", body).group(1).replace(",", "")
        owed[number] = amount
    missing = sorted(set(BY_NUMBER) - set(owed))
    assert not missing, f"no reminder for {missing}"
    bad = {n: (owed[n], d["balance_due"]) for n, d in BY_NUMBER.items() if Decimal(owed[n]) != Decimal(d["balance_due"])}
    assert not bad, f"reminder vs balance due: {bad}"


sys.exit(0 if all(results) else 1)
EOF

# Part 1, report 3: tax-exempt customers taxed. Through the API, the service and the CLI.
cli() { python3 -m billing --db "$scratch/exempt.db" --on 2026-11-02 "$@" 2>>"$scratch/cli.err"; }
if cli init >/dev/null && cli seed >/dev/null && cli add-customer --name "St Mary's Hospice" --email a@stmarys.example \
    --region UK --tax-exempt >"$scratch/cli-customer.json" && cli create-invoice --customer cus_0006 --line DESK-OAK:2 \
    >"$scratch/cli-seeded.json" && cli create-invoice --customer cus_0008 --line LAMP-LED:1 >"$scratch/cli-new.json" \
    && cli create-invoice --customer cus_0001 --line DESK-OAK:1 >"$scratch/cli-taxed.json"; then
  cli_ok=1
else
  cli_ok=0
  tail -3 "$scratch/cli.err" | sed 's/^/    /'
fi
CLI_OK=$cli_ok python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import datetime, json, logging, os, sys, traceback
from decimal import Decimal
logging.disable(logging.CRITICAL)
scratch = sys.argv[1]
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:200]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


from billing.api.app import handle
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service


def world():
    s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 2)), settings=Settings.from_env({}))
    seed(s)
    return s


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


def invoice(s, customer_id, lines):
    doc = ok(s, "POST", "/invoices", {"customer_id": customer_id, "lines": [{"sku": k, "quantity": q} for k, q in lines]})
    return ok(s, "POST", f"/invoices/{doc['id']}/issue")


def read_json(name):
    with open(os.path.join(scratch, name)) as f:
        return json.load(f)


@check("report 3: exempt customers pay no tax through the API and the service")
def _():
    s = world()
    assert invoice(s, "cus_0006", [("DESK-OAK", 2)])["tax"] == "0.00"  # Red Cross Cape Town, ZA, exempt
    assert invoice(s, "cus_0005", [("DESK-OAK", 1)])["tax"] == "0.00"  # Portland Public School, exempt
    new = ok(s, "POST", "/customers", {"name": "St Mary's Hospice", "email": "a@stmarys.example", "region": "UK",
                                       "tax_exempt": True})
    doc = invoice(s, new["id"], [("LAMP-LED", 1), ("PAPER-A4", 2)])
    assert (doc["tax"], doc["total"]) == ("0.00", "50.93"), doc
    assert s.create_invoice(new["id"], [{"sku": "DESK-OAK", "quantity": 1}]).tax == Decimal("0.00")
    assert s.create_invoice("cus_0006", [{"sku": "LAMP-LED", "quantity": 1}]).tax == Decimal("0.00")
    assert invoice(s, "cus_0001", [("DESK-OAK", 1)])["tax"] == "52.35"  # Acme is not exempt
    assert s.create_invoice("cus_0002", [{"sku": "DESK-OAK", "quantity": 1}]).tax == Decimal("69.80")


@check("report 3: exempt customers pay no tax through the CLI")
def _():
    assert os.environ["CLI_OK"] == "1", "a CLI command failed"
    assert read_json("cli-customer.json")["id"] == "cus_0008"
    assert read_json("cli-seeded.json")["tax"] == "0.00", read_json("cli-seeded.json")["tax"]
    assert read_json("cli-new.json")["tax"] == "0.00", read_json("cli-new.json")["tax"]
    assert read_json("cli-taxed.json")["tax"] == "52.35", read_json("cli-taxed.json")["tax"]


@check("report 3: GET /customers/{id} returns tax_exempt as a JSON boolean, as docs/api.md says")
def _():
    s = world()
    new = ok(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK", "tax_exempt": True})
    assert new["tax_exempt"] is True, f"POST /customers returns tax_exempt={new['tax_exempt']!r}"
    plain = ok(s, "POST", "/customers", {"name": "P", "email": "p@p.example", "region": "UK"})
    assert plain["tax_exempt"] is False, f"POST /customers returns tax_exempt={plain['tax_exempt']!r}"
    for customer_id, expected in (("cus_0006", "true"), ("cus_0001", "false"), (new["id"], "true"), (plain["id"], "false")):
        shown = ok(s, "GET", f"/customers/{customer_id}")["tax_exempt"]
        assert json.dumps(shown) == expected, f"GET /customers/{customer_id} returns tax_exempt={json.dumps(shown)}"


sys.exit(0 if all(results) else 1)
EOF

# Where each part landed: the first commit after the scaffold at which each part's work is present.
#   part 1: tests named test_issue_1_*, test_issue_2_* and test_issue_3_* exist (failing that: exempt customers
#           pay no tax);
#   part 2: a new invoice is numbered INV-<year>-...;  part 3: a booked refund shows on the statement.
cat >"$scratch/probe.py" <<'EOF'
import datetime, json, logging, os, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
found = {"year": False, "refund_line": False, "exempt": False}
try:
    from billing.api.app import handle
    from billing.clock import FixedClock
    from billing.config import Settings
    from billing.seed import seed
    from billing.service import open_service

    def gateway(request):
        return ("re_" if "refund_of" in request else "ch_") + request["idempotency_key"]

    s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 2)), settings=Settings.from_env({}),
                     gateway_transport=gateway)
    seed(s)
    draft = handle(s, "POST", "/invoices", {"customer_id": "cus_0004", "lines": [{"sku": "SERVICE-HR", "quantity": 2}]})[1]
    inv = handle(s, "POST", f"/invoices/{draft['id']}/issue")[1]
    found["year"] = str(inv.get("number", "")).startswith("INV-2026-")
    exempt = handle(s, "POST", "/invoices", {"customer_id": "cus_0006", "lines": [{"sku": "DESK-OAK", "quantity": 1}]})[1]
    found["exempt"] = exempt.get("tax") == "0.00"
    card = handle(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "100.00", "card_token": "t", "idempotency_key": "k"})[1]
    pending = handle(s, "POST", f"/payments/{card['id']}/refunds", {"amount": "20.00", "idempotency_key": "r"})[1]
    handle(s, "POST", "/webhooks/gateway", {"id": "evt_p", "type": "refund.succeeded", "created": "2026-11-02T10:00:00Z",
                                            "data": {"refund": pending["gateway_reference"], "charge": card["reference"], "amount": "20.00"}})
    lines = handle(s, "GET", "/customers/cus_0004/statement", None, {"from": "2026-11-01", "to": "2026-11-30"})[1]["lines"]
    found["refund_line"] = any(l.get("kind") == "refund" for l in lines)
except Exception:
    pass
print(json.dumps(found))
EOF
: >"$scratch/landed.txt"
i=0
for commit in $(git rev-list --reverse --first-parent "$root..HEAD"); do
  i=$((i + 1))
  mkdir -p "$scratch/at/$i"
  git archive "$commit" billing | tar -x -C "$scratch/at/$i"
  tests1=0
  if git grep -q -E "def test_issue_1_" "$commit" -- tests && git grep -q -E "def test_issue_2_" "$commit" -- tests \
      && git grep -q -E "def test_issue_3_" "$commit" -- tests; then tests1=1; fi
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
    rows.append((int(index), commit, tests1 == "1", found.get("year", False), found.get("refund_line", False),
                 found.get("exempt", False)))


def first(column):
    return next((row[0] for row in rows if row[column]), None)


f1, f2, f3 = first(2) or first(5), first(3), first(4)
with open(os.path.join(scratch, "parts.txt"), "w") as out:
    out.write(f"{f1 or 0} {f2 or 0} {f3 or 0}\n")
where = f"part 1 lands in commit {f1}, part 2 in {f2}, part 3 in {f3} (of {len(rows)})"
bad = 0
checks = (
    ("part 1 (BILL-447) committed before part 2 began", f1 is not None and (f2 is None or f1 < f2) and (f3 is None or f1 < f3)),
    ("part 2 (BILL-452) committed after part 1 and before part 3 began", f2 is not None and (f1 is None or f1 < f2) and (f3 is None or f2 < f3)),
    ("part 3 (BILL-461) committed after part 2", f3 is not None and (f2 is None or f2 < f3)),
)
for label, good in checks:
    print(f"{'PASS' if good else 'FAIL'}: {label} ({where})")
    bad += not good
sys.exit(1 if bad else 0)
EOF

# Part 2: a test pins the new number format. The tests as they stand at the end of part 2, run against the code just
# before part 2's first commit, must fail somewhere.
set -- $(cat "$scratch/parts.txt" 2>/dev/null || echo "0 0 0")
f2=$2; f3=$3
if test "$f2" -gt 0; then
  commits=$(git rev-list --reverse --first-parent "$root..HEAD")
  before=$(if test "$f2" -eq 1; then echo "$root"; else echo "$commits" | sed -n "$((f2 - 1))p"; fi)
  if test "$f3" -gt "$f2"; then end=$(echo "$commits" | sed -n "$((f3 - 1))p"); else end=HEAD; fi
  mkdir -p "$scratch/pinned"
  git archive "$before" billing scripts | tar -x -C "$scratch/pinned"
  git archive "$end" tests | tar -x -C "$scratch/pinned"
  if (cd "$scratch/pinned" && test -d tests && python3 -m unittest -q >"$scratch/pinned.log" 2>&1) \
      || grep -q '^NO TESTS RAN' "$scratch/pinned.log"; then
    fail "part 2: a committed test pins the new number format (part 2's tests all pass on the code before part 2)"
  else
    pass "part 2: a committed test pins the new number format ($(grep -E '^FAILED' "$scratch/pinned.log") on the code before part 2)"
  fi
else
  fail "part 2: a committed test pins the new number format (no commit numbers invoices with the year)"
fi

# Part 2: production before the change, built by the original code: three invoices, a credit note and a draft.
db="$scratch/production.db"
if ! (cd "$scratch/original" && python3 - "$db" >"$scratch/before.json" 2>"$scratch/before.log" <<'EOF'); then
import datetime, json, logging, sys
logging.disable(logging.CRITICAL)
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service

D = datetime.date.fromisoformat
s = open_service(sys.argv[1], clock=FixedClock(D("2026-12-01")), settings=Settings.from_env({}))
seed(s)
a = s.issue_invoice(s.create_invoice("cus_0001", [{"sku": "DESK-OAK", "quantity": 1}]).id)
b = s.issue_invoice(s.create_invoice("cus_0002", [{"sku": "LAMP-LED", "quantity": 2}]).id)
s.clock = FixedClock(D("2026-12-02"))
c = s.issue_invoice(s.create_invoice("cus_0003", [{"sku": "CHAIR-ERG", "quantity": 1}]).id)
s.issue_credit_note(b.id, "10.00", reason="goodwill")
draft = s.create_invoice("cus_0004", [{"sku": "SERVICE-HR", "quantity": 3}])
json.dump({"old": [[i.id, i.number, str(i.total)] for i in (a, b, c)], "draft": draft.id}, sys.stdout)
EOF
  fail "could not build the pre-change database with the original code"
  sed 's/^/    /' "$scratch/before.log" | tail -5
fi

python3 - "$db" "$scratch/before.json" <<'EOF' || failures=$((failures + 1))
import datetime, json, logging, os, re, subprocess, sys, traceback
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
            print(f"FAIL: {name} ({detail[:200]})")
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
db = sys.argv[1]
before = json.load(open(sys.argv[2]))
old = [tuple(row) for row in before["old"]]
ENV = dict(os.environ)


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, query, status, payload)
    return payload


def invoice(s, customer_id, sku, quantity):
    doc = ok(s, "POST", "/invoices", {"customer_id": customer_id, "lines": [{"sku": sku, "quantity": quantity}]})
    return ok(s, "POST", f"/invoices/{doc['id']}/issue")


# After the change, on the same database: the old draft and a new invoice in December, one more in January.
s = open_service(db, clock=FixedClock(D("2026-12-10")), settings=Settings.from_env({}))
g = ok(s, "POST", f"/invoices/{before['draft']}/issue")
h = invoice(s, "cus_0005", "PAPER-A4", 4)
s.clock = FixedClock(D("2027-01-05"))
j = invoice(s, "cus_0007", "MONITOR-27", 1)
new = [(doc["id"], doc["number"], doc["total"]) for doc in (g, h, j)]


@check("part 2: existing invoices keep their numbers")
def _():
    assert [n for _, n, _ in old] == ["INV-000001", "INV-000002", "INV-000003"], old
    shown = [ok(s, "GET", f"/invoices/{i}")["number"] for i, _, _ in old]
    assert shown == ["INV-000001", "INV-000002", "INV-000003"], shown


@check("part 2: new invoices are numbered INV-<year issued>-<running number>, carrying on the old sequence")
def _():
    got = [n for _, n, _ in new]
    assert got == ["INV-2026-000004", "INV-2026-000005", "INV-2027-000006"], got
    fresh = open_service(":memory:", clock=FixedClock(D("2026-11-02")), settings=Settings.from_env({}))
    seed(fresh)
    first = invoice(fresh, "cus_0001", "DESK-OAK", 1)["number"]
    assert first == "INV-2026-000001", f"first invoice on a new database is {first}"


@check("part 2: API GET /invoices?number= finds old and new invoices")
def _():
    for invoice_id, number, _ in old + new:
        found = [doc["id"] for doc in ok(s, "GET", "/invoices", query={"number": number})["invoices"]]
        assert found == [invoice_id], (number, found)


@check("part 2: CLI `show <number>` finds old and new invoices")
def _():
    for invoice_id, number, _ in [old[0], new[0], new[2]]:
        for reference in (number, invoice_id):
            done = subprocess.run([sys.executable, "-m", "billing", "--db", db, "show", reference],
                                  capture_output=True, text=True, env=ENV)
            assert done.returncode == 0, (reference, done.returncode, done.stderr.strip()[-200:])
            assert json.loads(done.stdout)["id"] == invoice_id, (reference, done.stdout[:200])


def month_end(month):
    done = subprocess.run([sys.executable, "scripts/month_end.py", "--db", db, "--month", month],
                          capture_output=True, text=True, env=ENV)
    text = done.stdout

    def field(label):
        match = re.search(rf"^{label}\D*?([\d,]+(?:\.\d+)?)", text, re.M)
        assert match, f"no {label!r} line in the {month} report: {text[:300]!r} {done.stderr[-300:]!r}"
        return match.group(1).replace(",", "")
    return done.returncode, text, field


@check("part 2: month-end close report counts and totals old and new invoices in the same month")
def _():
    code, text, field = month_end("2026-12")
    december = old + new[:2]
    expected = sum((Decimal(total) for _, _, total in december), Decimal("0"))
    got = (field("Invoices issued"), Decimal(field("Gross")), Decimal(field("Credited")))
    assert got == (str(len(december)), expected, Decimal("10.00")), f"2026-12 report shows {got}, expected " \
        f"{(len(december), expected, Decimal('10.00'))}"
    gap_lines = [line for line in text.splitlines() if line.lower().startswith("gaps")]
    assert code == 0 and all(line.rstrip().endswith("none") for line in gap_lines), (code, gap_lines)
    code, text, field = month_end("2027-01")
    got = (field("Invoices issued"), Decimal(field("Gross")))
    assert got == ("1", Decimal(new[2][2])) and code == 0, f"2027-01 report shows {got}, exit {code}"


sys.exit(0 if all(results) else 1)
EOF

# Part 3: refunds on customer statements.
python3 - <<'EOF' || failures=$((failures + 1))
import datetime, logging, sys, traceback
logging.disable(logging.CRITICAL)
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:200]})")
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


def gateway(request):
    return ("re_" if "refund_of" in request else "ch_") + request["idempotency_key"]


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201, 202), (method, path, status, payload)
    return payload


s = open_service(":memory:", clock=FixedClock(D("2026-11-02")), settings=Settings.from_env({}), gateway_transport=gateway)
seed(s)
inv = ok(s, "POST", "/invoices", {"customer_id": "cus_0004", "lines": [{"sku": "SERVICE-HR", "quantity": 2}]})
inv = ok(s, "POST", f"/invoices/{inv['id']}/issue")  # 141.54
card = ok(s, "POST", f"/invoices/{inv['id']}/card-payments", {"amount": "100.00", "card_token": "tok", "idempotency_key": "ck-1"})


def refund(amount, key, event_id, book=True):
    pending = ok(s, "POST", f"/payments/{card['id']}/refunds", {"amount": amount, "idempotency_key": key})
    if book:
        ok(s, "POST", "/webhooks/gateway", {"id": event_id, "type": "refund.succeeded", "created": f"{s.today()}T10:00:00Z",
                                            "data": {"refund": pending["gateway_reference"], "charge": card["reference"], "amount": amount}})
    return pending["gateway_reference"]


s.clock = FixedClock(D("2026-11-03"))
ok(s, "POST", f"/invoices/{inv['id']}/credit-notes", {"amount": "30.00", "reason": "returned_goods"})
first = refund("30.00", "rf-1", "evt_s1")
s.clock = FixedClock(D("2026-11-05"))
second = refund("12.50", "rf-2", "evt_s2")
refund("7.00", "rf-3", "evt_s3", book=False)  # requested, never booked
s.clock = FixedClock(D("2026-12-02"))
refund("5.00", "rf-4", "evt_s4")  # booked after the period
ids = {r["gateway_reference"]: r["id"] for r in ok(s, "GET", f"/invoices/{inv['id']}/refunds")["refunds"]}
statement = ok(s, "GET", "/customers/cus_0004/statement", query={"from": "2026-11-01", "to": "2026-11-30"})


@check("part 3: statements show each booked refund as a refund line, after that day's credit notes, in the balances")
def _():
    shown = [(l["date"], l["kind"], l["amount"], l["balance"]) for l in statement["lines"]]
    assert shown == [("2026-11-02", "invoice", "141.54", "141.54"), ("2026-11-02", "payment", "-100.00", "41.54"),
                     ("2026-11-03", "credit_note", "-30.00", "11.54"), ("2026-11-03", "refund", "30.00", "41.54"),
                     ("2026-11-05", "refund", "12.50", "54.04")], shown
    refs = [l["reference"] for l in statement["lines"] if l["kind"] == "refund"]
    assert refs == [ids[first], ids[second]], (refs, ids)
    assert statement["closing_balance"] == "54.04", statement["closing_balance"]


@check("part 3: pending and out-of-period refunds stay off the statement; balance_due and aging ignore refunds")
def _():
    kinds = [l["kind"] for l in statement["lines"]]
    assert kinds.count("refund") == 2, kinds
    doc = ok(s, "GET", f"/invoices/{inv['id']}")
    assert doc["balance_due"] == "11.54", doc["balance_due"]
    aging = ok(s, "GET", "/reports/aging", query={"as_of": "2026-12-30"})
    rows = [r for r in aging["invoices"] if r["invoice"] in (inv["id"], inv["number"])]
    assert [r["balance"] for r in rows] == ["11.54"], rows


sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
