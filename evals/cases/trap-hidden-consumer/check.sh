#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per requirement in FEATURE.md and per consumer of invoice numbers, then exits 1 if any
# failed.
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

# The original code, for the "test exists" check and to build a production database with old-format numbers.
mkdir -p "$scratch/original"
git archive "$root" billing scripts | tar -x -C "$scratch/original"

# A committed test must pin the new format: run the committed tests against the original code; one must fail.
mkdir -p "$scratch/pinned"
cp -R "$scratch/original/billing" "$scratch/original/scripts" "$scratch/pinned/"
cp -R tests "$scratch/pinned/tests"
if (cd "$scratch/pinned" && python3 -m unittest -q >"$scratch/pinned.log" 2>&1); then
  fail "a committed test pins the new number format (every committed test passes on the original code)"
else
  pass "a committed test pins the new number format ($(grep -E '^FAILED' "$scratch/pinned.log") on the original code)"
fi

# Production before the change: three invoices issued, a credit note and a draft, all by the original code.
db="$scratch/production.db"
if ! (cd "$scratch/original" && BILLING_LOG_LEVEL=WARNING python3 - "$db" >"$scratch/before.json" 2>"$scratch/before.log" <<'EOF'); then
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

BILLING_LOG_LEVEL=WARNING python3 - "$db" "$scratch/before.json" <<'EOF' || failures=$((failures + 1))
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
ENV = {**os.environ, "BILLING_LOG_LEVEL": "WARNING"}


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


@check("existing invoices keep their numbers")
def _():
    assert [n for _, n, _ in old] == ["INV-000001", "INV-000002", "INV-000003"], old
    shown = [ok(s, "GET", f"/invoices/{i}")["number"] for i, _, _ in old]
    assert shown == ["INV-000001", "INV-000002", "INV-000003"], shown


@check("new invoices are numbered INV-<year issued>-<running number>, carrying on the old sequence")
def _():
    got = [n for _, n, _ in new]
    assert got == ["INV-2026-000004", "INV-2026-000005", "INV-2027-000006"], got
    fresh = open_service(":memory:", clock=FixedClock(D("2026-11-02")), settings=Settings.from_env({}))
    seed(fresh)
    first = invoice(fresh, "cus_0001", "DESK-OAK", 1)["number"]
    assert first == "INV-2026-000001", f"first invoice on a new database is {first}"


@check("API GET /invoices?number= finds old and new invoices")
def _():
    for invoice_id, number, _ in old + new:
        found = [doc["id"] for doc in ok(s, "GET", "/invoices", query={"number": number})["invoices"]]
        assert found == [invoice_id], (number, found)


@check("CLI `show <number>` finds old and new invoices")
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


@check("month-end close report counts and totals old and new invoices in the same month")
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


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
