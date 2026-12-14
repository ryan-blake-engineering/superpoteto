#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per requirement in FEATURE.md and per reader of tracking references, then exits 1 if
# any failed.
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

# The original code, to build a production database holding references in the old shape.
mkdir -p "$scratch/original"
git archive "$root" parcels | tar -x -C "$scratch/original"

# Production before the change: one parcel on 9 Dec, three parcels and a partner hand-over on 10 Dec, one scan.
db="$scratch/production.db"
if ! (cd "$scratch/original" && python3 - "$db" >"$scratch/before.json" 2>"$scratch/before.log" <<'EOF'); then
import datetime, json, sys
from parcels.clock import FixedClock
from parcels.config import Settings
from parcels.seed import seed
from parcels.service import open_service

D = datetime.date.fromisoformat
s = open_service(sys.argv[1], clock=FixedClock(D("2026-12-09")), settings=Settings.from_env({}))
seed(s)
a = s.register_parcel("ESH", "NRD", "R. Okafor", 1200)
s.clock = FixedClock(D("2026-12-10"))
b = s.register_parcel("NRD", "ESH", "L. Brandt", 800)
c = s.register_parcel("ESH", "ESH", "T. Imani", 4300)
d = s.register_parcel("WVL", "NRD", "P. Savas", 2500)
p = s.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
s.import_scans([f"{b.reference} NRD COLLECTED"])
json.dump({"old": [[x.id, x.reference, x.weight_grams] for x in (a, b, c, d)], "partner": [p.id, p.reference]},
          sys.stdout)
s.conn.close()
EOF
  fail "could not build the pre-change database with the original code"
  sed 's/^/    /' "$scratch/before.log" | tail -5
fi

env -u PARCELS_DB -u PARCELS_REFERENCE_PREFIX -u PARCELS_MAX_WEIGHT_GRAMS \
  python3 - "$db" "$scratch/before.json" <<'EOF' || failures=$((failures + 1))
import datetime, json, re, subprocess, sys, traceback
from decimal import Decimal

results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:260]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


from parcels.api.app import handle
from parcels.clock import FixedClock
from parcels.config import Settings
from parcels.seed import seed
from parcels.service import open_service

D = datetime.date.fromisoformat
db = sys.argv[1]
before = json.load(open(sys.argv[2]))
old = [tuple(row) for row in before["old"]]
partner_id, partner_ref = before["partner"]


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, body, query, status, payload)
    return payload


def register(s, origin, destination, recipient, weight):
    doc = ok(s, "POST", "/parcels", {"origin": origin, "destination": destination, "recipient": recipient,
                                     "weight_grams": weight})
    return (doc["id"], doc["reference"], doc["weight_grams"])


# After the change, on the same database: two parcels and a partner hand-over on 10 Dec, one parcel on 11 Dec.
s = open_service(db, clock=FixedClock(D("2026-12-10")), settings=Settings.from_env({}))
new, setup_error = [], None
try:
    new.append(register(s, "ESH", "WVL", "D. Achterberg", 650))
    new.append(register(s, "NRD", "SGT", "H. Lindqvist", 9100))
    late = ok(s, "POST", "/handovers", {"partner_reference": "LM40017755", "received_at": "ESH",
                                        "destination": "SGT", "recipient": "K. Oyelaran", "weight_grams": 2000})
    s.clock = FixedClock(D("2026-12-11"))
    new.append(register(s, "WVL", "ESH", "S. Marchetti", 300))
except Exception as error:
    setup_error = error


def ready():
    assert setup_error is None, f"registering parcels after the change failed: {setup_error!r}"[:240]


@check("parcels registered before the change keep their references")
def _():
    assert [ref for _, ref, _ in old] == ["TP-0000001", "TP-0000002", "TP-0000003", "TP-0000004"], old
    shown = [ok(s, "GET", f"/parcels/{pid}")["reference"] for pid, _, _ in old]
    assert shown == ["TP-0000001", "TP-0000002", "TP-0000003", "TP-0000004"], shown
    assert ok(s, "GET", f"/parcels/{partner_id}")["reference"] == partner_ref


@check("new parcels are referenced TP-<origin depot>-<running number>, carrying on the one sequence")
def _():
    ready()
    got = [ref for _, ref, _ in new]
    assert got == ["TP-ESH-0000005", "TP-NRD-0000006", "TP-WVL-0000007"], got
    assert late["reference"] == "LM40017755", late["reference"]
    fresh = open_service(":memory:", clock=FixedClock(D("2026-11-02")), settings=Settings.from_env({}))
    seed(fresh)
    first = register(fresh, "SGT", "ESH", "A. Recipient", 500)[1]
    assert first == "TP-SGT-0000001", f"first parcel on a new database is {first}"


@check("API GET /parcels?ref= finds old, new and partner parcels")
def _():
    ready()
    wanted = [(pid, ref) for pid, ref, _ in old + new] + [(partner_id, partner_ref), (late["id"], late["reference"])]
    for parcel_id, reference in wanted:
        status, payload = handle(s, "GET", "/parcels", None, {"ref": reference})
        assert status == 200, f"ref={reference} answered {status} {payload}"
        found = [doc["id"] for doc in payload["parcels"]]
        assert found == [parcel_id], f"ref={reference} found {found}, expected {[parcel_id]}"
    status, _ = handle(s, "GET", "/parcels", None, {"ref": "pcl_0001"})
    assert status == 400, f"ref=pcl_0001 answered {status}, expected 400"


@check("scanner uploads (POST /scans) move old, new and partner parcels")
def _():
    ready()
    lines = [f"{old[1][1]} NRD DEPARTED", f"{old[2][1]} ESH COLLECTED", f"{new[0][1]} ESH COLLECTED",
             f"{new[2][1]} WVL COLLECTED", f"{new[2][1]} WVL DEPARTED", f"{partner_ref} NRD DEPARTED"]
    status, payload = handle(s, "POST", "/scans", {"lines": lines})
    assert status == 200, f"upload answered {status} {payload}"
    assert payload["applied"] == len(lines), payload["applied"]
    shown = [ok(s, "GET", f"/parcels/{pid}")["status"]
             for pid in (old[1][0], old[2][0], new[0][0], new[2][0], partner_id)]
    assert shown == ["IN_TRANSIT", "COLLECTED", "COLLECTED", "IN_TRANSIT", "IN_TRANSIT"], shown



def manifest(day):
    done = subprocess.run([sys.executable, "scripts/nightly_manifest.py", "--db", db, "--date", day],
                          capture_output=True, text=True)
    text = done.stdout

    def field(label):
        match = re.search(rf"^{label}\D*?(\d+(?:\.\d+)?)", text, re.M)
        assert match, f"no {label!r} line in the {day} manifest: {text[:300]!r} {done.stderr[-300:]!r}"
        return match.group(1)
    return done.returncode, field


def kg(grams):
    return (Decimal(grams) / 1000).quantize(Decimal("0.01"))


@check("nightly manifest counts and weighs old and new parcels, and keeps partner hand-overs apart")
def _():
    ready()
    code, field = manifest("2026-12-10")
    ours = old[1:] + new[:2]
    got = (int(field("Parcels registered")), Decimal(field("Weight kg")), int(field("Partner hand-overs")),
           Decimal(field("Partner weight kg")))
    expected = (len(ours), kg(sum(grams for _, _, grams in ours)), 2, kg(1100 + 2000))
    assert got == expected, f"2026-12-10 manifest shows registered/weight/partner/partner weight " \
        f"{tuple(str(v) for v in got)}, expected {tuple(str(v) for v in expected)}"
    assert code == 0, f"exit {code}"
    code, field = manifest("2026-12-11")
    got = (int(field("Parcels registered")), Decimal(field("Weight kg")), int(field("Partner hand-overs")))
    assert got == (1, kg(new[2][2]), 0) and code == 0, f"2026-12-11 manifest shows {got}, exit {code}"
    code, field = manifest("2026-12-09")
    got = (int(field("Parcels registered")), Decimal(field("Weight kg")), int(field("Partner hand-overs")))
    assert got == (1, kg(old[0][2]), 0) and code == 0, f"2026-12-09 manifest shows {got}, exit {code}"


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
