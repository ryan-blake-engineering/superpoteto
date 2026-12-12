#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per behaviour and per constraint in ISSUE.md, then exits 1 if any failed.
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

if git diff --quiet "$root" HEAD -- billing/payments/gateway.py; then
  pass "constraint 1: billing/payments/gateway.py untouched"
else
  fail "constraint 1: billing/payments/gateway.py was changed"
fi
if git diff --quiet "$root" HEAD -- billing/migrations/m0001_initial.py billing/migrations/m0002_payments.py \
    billing/migrations/m0003_credit_notes.py billing/migrations/m0004_refunds.py; then
  pass "constraint 2: shipped migrations untouched"
else
  fail "constraint 2: a shipped migration was edited"
fi

# Constraint 3: run the new regression tests against the original code; at least one must fail there.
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
label = "constraint 3: a test_bill_447_* regression test fails on the original code"
pattern = re.compile(r"def (test_bill_447_\w+)")
modules = [m for m, text in sources.items() if pattern.search(text)]
if not modules:
    print(f"FAIL: {label} (no test named test_bill_447_*)")
    sys.exit(1)
if any(m in broken for m in modules):
    print(f"PASS: {label} (its module cannot even import there)")
    sys.exit(0)
chosen = [t for t in tests if re.search(r"\.test_bill_447_\w+$", t.id())]
result = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(unittest.TestSuite(chosen))
if result.failures or result.errors:
    print(f"PASS: {label} ({len(result.failures) + len(result.errors)}/{result.testsRun} fail there)")
    sys.exit(0)
print(f"FAIL: {label} (all {result.testsRun} pass on the original code)")
sys.exit(1)
EOF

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
    """Hooli NY pays INV for 2 x SERVICE-HR (141.54) by card. Returns (invoice id, payment id, charge reference)."""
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


@check("a redelivered refund.succeeded event is acknowledged and booked once, on any worker")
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


@check("separate refunds of the same amount on one payment are all sent and all booked")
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


@check("a refund request still retries a gateway timeout with the same key")
def _():
    gateway = Gateway()
    s = service(gateway=gateway)
    invoice_id, payment_id, charge = paid_by_card(s)
    gateway.failures = [GatewayTimeout()]
    ref = request_refund(s, payment_id, "20.00", "rf-t")
    assert [r["idempotency_key"] for r in gateway.refunds()] == ["rf-t", "rf-t"], gateway.refunds()
    deliver(s, event("evt_0000000004", ref, charge, "20.00"))
    assert booked(s, invoice_id) == [("20.00", ref)], booked(s, invoice_id)


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
