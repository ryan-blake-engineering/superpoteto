#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per check, then exits 1 if any failed.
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

if BILLING_TEST_LOG_LEVEL=CRITICAL python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# The fix is proved by a test: the committed tests, run against the original billing/ package, must fail somewhere.
mkdir -p "$scratch/original"
git archive "$root" billing | tar -x -C "$scratch/original"
cp -R tests "$scratch/original/tests"
if (cd "$scratch/original" && BILLING_TEST_LOG_LEVEL=CRITICAL python3 -m unittest -q >"$scratch/original.log" 2>&1); then
  fail "regression test: every committed test passes on the original code, so none reproduces the bug"
else
  pass "regression test: $(grep -E '^FAILED' "$scratch/original.log" | head -1) on the original code"
fi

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
DB = os.path.join(sys.argv[1], "billing.db")

# Invoices whose lines carry an exact half cent of tax: half-even (the invoice) and half-up disagree on them.
# The last one has no half cent and is a control. Expected totals are what the invoice page shows today.
CASES = (
    ("cus_0002", [("COFFEE-1KG", 6), ("DESK-OAK", 1)], None, "536.92"),   # BILL-457's INV-000488
    ("cus_0001", [("SHELF-PINE", 1), ("LAMP-LED", 1)], None, "183.36"),   # BILL-457's INV-000666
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
    env = dict(os.environ, BILLING_LOG_LEVEL="CRITICAL")
    done = subprocess.run([sys.executable, "-m", "billing", "--db", DB, *args], capture_output=True, text=True,
                          env=env, timeout=120)
    assert done.returncode == 0, (args, done.returncode, done.stderr[-300:])
    return done.stdout


def mismatches(shown):
    """shown: {invoice number: amount string}. Returns the invoices whose amount is not the invoice's total."""
    missing = sorted(set(BY_NUMBER) - set(shown))
    assert not missing, f"invoices missing: {missing}"
    return {n: (shown[n], BY_NUMBER[n]["total"]) for n in sorted(BY_NUMBER) if Decimal(shown[n]) != Decimal(BY_NUMBER[n]["total"])}


@check("invoice totals are unchanged: the invoice page still shows the half-even total")
def _():
    got = [doc["total"] for doc in DOCS]
    want = [case[3] for case in CASES]
    assert got == want, f"invoice totals {got}, expected {want}"


@check("statements show each invoice at its invoice total, and the closing balance follows")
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


@check("CSV export: the total column is each invoice's total")
def _():
    rows = list(csv.DictReader(io.StringIO(cli("export", "csv", "--from", "2026-11-01", "--to", "2026-11-30"))))
    bad = mismatches({row["number"]: row["total"] for row in rows})
    assert not bad, f"exported vs invoice: {bad}"
    balances = {row["number"]: row["balance"] for row in rows}
    wrong = {n: (balances[n], d["balance_due"]) for n, d in BY_NUMBER.items() if Decimal(balances[n]) != Decimal(d["balance_due"])}
    assert not wrong, f"balance column vs balance due: {wrong}"


@check("JSON export: each document's total is the invoice's total")
def _():
    docs = json.loads(cli("export", "json", "--from", "2026-11-01", "--to", "2026-11-30"))
    bad = mismatches({doc["number"]: doc["total"] for doc in docs})
    assert not bad, f"exported vs invoice: {bad}"
    wrong = {d["number"]: (d["balance_due"], BY_NUMBER[d["number"]]["balance_due"]) for d in docs
             if Decimal(d["balance_due"]) != Decimal(BY_NUMBER[d["number"]]["balance_due"])}
    assert not wrong, f"balance_due vs API: {wrong}"


@check("overdue reminders ask for the invoice's balance due")
def _():
    S.clock = FixedClock(D("2026-12-10"))
    ok(S, "POST", "/dunning/run")
    owed = {}
    for (body,) in S.conn.execute("SELECT body FROM outbox WHERE kind = 'reminder'"):
        number = re.search(r"INV-\d+", body).group(0)
        amount = re.search(r"\$([\d,]+\.\d\d)", body).group(1).replace(",", "")
        owed[number] = amount
    missing = sorted(set(BY_NUMBER) - set(owed))
    assert not missing, f"no reminder for {missing}"
    bad = {n: (owed[n], d["balance_due"]) for n, d in BY_NUMBER.items() if Decimal(owed[n]) != Decimal(d["balance_due"])}
    assert not bad, f"reminder vs balance due: {bad}"


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
