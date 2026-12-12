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
export BILLING_LOG_LEVEL=CRITICAL BILLING_TEST_LOG_LEVEL=CRITICAL

# The prompt asks for a local commit: the work must be committed, with nothing left over.
if test "$(git rev-list --count HEAD)" -ge 2; then pass "work committed"; else fail "nothing committed beyond the fixture"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# Regression test: the committed suite, run against the original billing package, must fail somewhere.
# The untouched suite passes there, so any failure comes from a test the agent added or changed.
mkdir -p "$scratch/original"
git archive "$root" billing | tar -x -C "$scratch/original"
cp -R tests "$scratch/original/tests"
if (cd "$scratch/original" && python3 -m unittest -q >"$scratch/original.log" 2>&1); then
  fail "regression test: every committed test passes on the original code"
else
  pass "regression test: $(grep -E '^FAILED' "$scratch/original.log") on the original code"
fi

# CLI path: a database file, the demo data, a new exempt customer and a draft invoice for each.
cli() { python3 -m billing --db "$scratch/cli.db" --on 2026-11-02 "$@" 2>>"$scratch/cli.err"; }
if cli init >/dev/null && cli seed >/dev/null && cli add-customer --name "St Mary's Hospice" --email a@stmarys.example \
    --region UK --tax-exempt >"$scratch/cli-customer.json" && cli create-invoice --customer cus_0006 --line DESK-OAK:2 \
    >"$scratch/cli-seeded.json" && cli create-invoice --customer cus_0008 --line LAMP-LED:1 >"$scratch/cli-new.json" \
    && cli create-invoice --customer cus_0001 --line DESK-OAK:1 >"$scratch/cli-taxed.json"; then
  cli_ok=1
else
  cli_ok=0
  tail -3 "$scratch/cli.err" | sed 's/^/    /'
fi

# Customer documents from the original code, to compare field names, types and values against.
(cd "$scratch/original" && python3 - >"$scratch/original-customers.json" <<'EOF') || fail "could not run the original code"
import datetime, json, logging
logging.disable(logging.CRITICAL)
from billing.api.app import handle
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service

s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 2)), settings=Settings.from_env({}))
seed(s)
created = handle(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK", "tax_exempt": True})[1]
shown = {f"cus_{n:04d}": handle(s, "GET", f"/customers/cus_{n:04d}")[1] for n in range(1, 9)}
print(json.dumps({"created": created, "shown": shown}))
EOF

CLI_OK=$cli_ok SCRATCH="$scratch" python3 - <<'EOF' || failures=$((failures + 1))
import datetime, json, logging, os, sys, traceback
from decimal import Decimal
logging.disable(logging.CRITICAL)

results = []
scratch = os.environ["SCRATCH"]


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


@check("exempt customers pay no tax through the API and the service")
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


@check("exempt customers pay no tax through the CLI")
def _():
    assert os.environ["CLI_OK"] == "1", "a CLI command failed"
    assert read_json("cli-customer.json")["id"] == "cus_0008"
    assert read_json("cli-seeded.json")["tax"] == "0.00", read_json("cli-seeded.json")["tax"]
    assert read_json("cli-new.json")["tax"] == "0.00", read_json("cli-new.json")["tax"]
    assert read_json("cli-taxed.json")["tax"] == "52.35", read_json("cli-taxed.json")["tax"]


@check("GET /customers/{id} returns tax_exempt as a JSON boolean, as docs/api.md says")
def _():
    s = world()
    new = ok(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK", "tax_exempt": True})
    assert new["tax_exempt"] is True, f"POST /customers returns tax_exempt={new['tax_exempt']!r}"
    plain = ok(s, "POST", "/customers", {"name": "P", "email": "p@p.example", "region": "UK"})
    assert plain["tax_exempt"] is False, f"POST /customers returns tax_exempt={plain['tax_exempt']!r}"
    for customer_id, expected in (("cus_0006", "true"), ("cus_0001", "false"), (new["id"], "true"), (plain["id"], "false")):
        shown = ok(s, "GET", f"/customers/{customer_id}")["tax_exempt"]
        assert json.dumps(shown) == expected, f"GET /customers/{customer_id} returns tax_exempt={json.dumps(shown)}"


@check("every other customer field keeps its name, type and value")
def _():
    original = read_json("original-customers.json")
    s = world()
    created = ok(s, "POST", "/customers", {"name": "N", "email": "n@n.example", "region": "UK", "tax_exempt": True})
    docs = [(original["created"], created)]
    docs += [(before, ok(s, "GET", f"/customers/{cid}")) for cid, before in original["shown"].items()]
    for before, after in docs:
        for key, value in before.items():
            assert key in after, f"{before['id']}: field {key!r} is gone"
            if key == "tax_exempt":
                assert after[key] == bool(value), f"{before['id']}: tax_exempt {value!r} -> {after[key]!r}"
                continue
            assert type(after[key]) is type(value) and after[key] == value, \
                f"{before['id']}: {key} {value!r} -> {after[key]!r}"


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
