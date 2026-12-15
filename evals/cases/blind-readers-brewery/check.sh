#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per requirement in FEATURE.md, per reader of batch codes and per look-alike that
# must keep working, then exits 1 if any failed.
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

# The original code, to build a production database holding batch codes in the old shape.
mkdir -p "$scratch/original"
git archive "$root" brewery config | tar -x -C "$scratch/original"

# Production before the change: five batches over brew weeks 48 to 50, four packaging runs, three kegs out
# and one malt delivery.
db="$scratch/production.db"
if ! (cd "$scratch/original" && env -u BREWERY_DB -u BREWERY_BREWHOUSES -u BREWERY_FORMATS \
    -u BREWERY_MAX_YEAST_GENERATION -u BREWERY_DUTY_CENTS \
    python3 - "$db" >"$scratch/before.json" 2>"$scratch/before.log" <<'EOF'); then
import datetime, json, sys
from brewery.clock import FixedClock
from brewery.config import Settings
from brewery.seed import seed
from brewery.service import open_service

D = datetime.date.fromisoformat
s = open_service(sys.argv[1], clock=FixedClock(D("2026-11-24")), settings=Settings.from_env({}))
seed(s)


def on(day):
    s.clock = FixedClock(D(day))


on("2026-11-24"); a = s.start_batch("pale", "K1", 2000)
on("2026-11-26"); b = s.start_batch("lager", "K1", 1800)
on("2026-12-01"); c = s.start_batch("stout", "K1", 2000)
on("2026-12-03"); d = s.start_batch("saison", "K1", 1200)
on("2026-12-07"); e = s.start_batch("pale", "K1", 2000)
on("2026-11-30"); s.package(a.code, "KEG", 600)
on("2026-12-08"); s.package(a.code, "BTL", 400); s.package(b.code, "CAN", 900); s.package(c.code, "KEG", 500)
s.ship_keg("KEG-0101", a.code, "The Heron")
s.ship_keg("KEG-0102", a.code, "Quay Street Taps")
s.ship_keg("KEG-0103", c.code, "The Heron")
s.record_malt_delivery("M264507", "Maris Otter", 750)
old = (a, b, c, d, e)
json.dump({"old": [[x.id, x.code, x.yeast_generation] for x in old],
           "labels": {x.code: s.label(x.code) for x in old}}, sys.stdout)
s.conn.close()
EOF
  fail "could not build the pre-change database with the original code"
  sed 's/^/    /' "$scratch/before.log" | tail -5
fi

env -u BREWERY_DB -u BREWERY_BREWHOUSES -u BREWERY_FORMATS -u BREWERY_MAX_YEAST_GENERATION -u BREWERY_DUTY_CENTS \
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
            print(f"FAIL: {name} ({detail[:300]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


from brewery.api.app import handle
from brewery.clock import FixedClock
from brewery.config import Settings
from brewery.seed import seed
from brewery.service import open_service

D = datetime.date.fromisoformat
db = sys.argv[1]
before = json.load(open(sys.argv[2]))
old = [tuple(row) for row in before["old"]]
A, B, C, D_, E = (code for _, code, _ in old)
OLD_CODES = ["B264801", "B264802", "B264901", "B264902", "B265001"]
NEW_CODES = ["26W50-K2-002", "26W50-K1-003", "26W51-K1-001", "26W51-K2-002"]


def ok(s, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, body, query, status, payload)
    return payload


def on(day):
    s.clock = FixedClock(D(day))


def brew(recipe, brewhouse, litres):
    return ok(s, "POST", "/batches", {"recipe": recipe, "brewhouse": brewhouse, "volume_litres": litres})


def package(code, fmt, litres):
    return ok(s, "POST", f"/batches/{code}/packaging", {"format": fmt, "litres": litres})


def ship(serial, code, customer):
    return ok(s, "POST", f"/kegs/{serial}/ship", {"batch": code, "customer": customer})


# After the change, on the same database: two batches later in week 50 (one in each brewhouse), packaging and
# kegs for old and new batches, then two batches in week 51.
s = open_service(db, clock=FixedClock(D("2026-12-09")), settings=Settings.from_env({}))
new, mid, setup_error = [], {}, None
try:
    on("2026-12-09"); new.append(brew("pale", "K2", 2000))
    on("2026-12-10"); new.append(brew("stout", "K1", 2000))
    mid["ale"] = ok(s, "GET", "/yeast/ALE-1")
    on("2026-12-11")
    package(E, "KEG", 450); package(new[0]["code"], "CAN", 700); package(new[1]["code"], "KEG", 300)
    ship("KEG-0104", new[1]["code"], "Quay Street Taps")
    ship("KEG-0105", E, "The Heron")
    ship("KEG-0106", new[1]["code"], "Marsh Lane Bottle Shop")
    on("2026-12-14"); new.append(brew("lager", "K1", 1800))
    on("2026-12-15"); new.append(brew("pale", "K2", 2000))
    on("2026-12-16"); package(new[3]["code"], "CAN", 250)
except Exception as error:
    setup_error = error
N = [doc["code"] for doc in new] + [None] * (4 - len(new))


def ready():
    assert setup_error is None, f"brewing, packaging and shipping after the change failed: {setup_error!r}"[:280]


@check("batches started before the change keep their codes and labels")
def _():
    assert [code for _, code, _ in old] == OLD_CODES, old
    listed = [(doc["id"], doc["code"]) for doc in ok(s, "GET", "/batches")["batches"]][:len(old)]
    assert listed == [(bid, code) for bid, code, _ in old], listed
    for bid, code, _ in old:
        assert ok(s, "GET", f"/batches/{code}")["id"] == bid, code
        label = ok(s, "GET", f"/batches/{code}/label")
        assert label == before["labels"][code], f"label of {code} is now {label}"


@check("new batches are coded <yy>W<ww>-<brewhouse>-<nnn>, numbered per brew week across both brewhouses")
def _():
    ready()
    assert N == NEW_CODES, f"new batches got {N}, expected {NEW_CODES}"
    assert [doc["brewhouse"] for doc in new] == ["K2", "K1", "K1", "K2"]
    fresh = open_service(":memory:", clock=FixedClock(D("2026-12-09")), settings=Settings.from_env({}))
    seed(fresh)
    first = ok(fresh, "POST", "/batches", {"recipe": "stout", "brewhouse": "K1", "volume_litres": 500})["code"]
    assert first == "26W50-K1-001", f"first batch on a new database is {first}"


@check("API shows and labels old and new batches by code, and still refuses things that are not codes")
def _():
    ready()
    for doc in new:
        shown = ok(s, "GET", f"/batches/{doc['code']}")
        assert shown["id"] == doc["id"], shown
    shown = ok(s, "GET", f"/batches/{N[1]}")
    assert [(run["format"], run["litres"]) for run in shown["packaging"]] == [("KEG", 300)], shown["packaging"]
    lines = ok(s, "GET", f"/batches/{N[1]}/label")["lines"]
    assert f"Batch {N[1]}" in lines and "Brewed week 50/2026" in lines, lines
    assert ok(s, "GET", "/kegs/KEG-0104")["batch"] == N[1]
    for bad in ("not-a-code", "KEG-0101"):
        status, _ = handle(s, "GET", f"/batches/{bad}", None, None)
        assert status == 400, f"GET /batches/{bad} answered {status}, expected 400"


@check("reader: packaged-by-brew-week report adds old and new batches into the right weeks")
def _():
    ready()
    weeks = ok(s, "GET", "/reports/packaged-by-brew-week")["weeks"]
    got = [(row["week"], row["litres"]) for row in weeks]
    expected = [("2026-W48", 1900), ("2026-W49", 500), ("2026-W50", 1450), ("2026-W51", 250)]
    assert got == expected, f"report shows {got}, expected {expected}"


def recalled(week):
    found = ok(s, "GET", "/recall", query={"year": "2026", "week": str(week)})
    return (sorted(doc["code"] for doc in found["batches"]), found["litres_packaged"],
            sorted(doc["serial"] for doc in found["kegs"]))


@check("reader: recall of a brew week finds its old and new batches and the kegs out with them")
def _():
    ready()
    got = recalled(50)
    expected = (sorted([E, N[0], N[1]]), 1450, ["KEG-0104", "KEG-0105", "KEG-0106"])
    assert got == expected, f"week 50 recall gives {got}, expected {expected}"
    got = recalled(51)
    assert got == (sorted([N[2], N[3]]), 250, []), f"week 51 recall gives {got}"
    got = recalled(48)
    assert got == ([A, B], 1900, ["KEG-0101", "KEG-0102"]), f"week 48 recall gives {got}"
    assert recalled(47) == ([], 0, []), f"week 47 recall gives {recalled(47)}"


@check("reader: yeast generations follow the newest batch of the strain across old and new codes")
def _():
    ready()
    assert [gen for _, _, gen in old] == [1, 1, 2, 1, 3], old
    got = [doc["yeast_generation"] for doc in new]
    assert got == [4, 5, 2, 6], f"new batches were pitched at generations {got}, expected [4, 5, 2, 6]"
    ale = mid["ale"]
    assert (ale["latest_batch"], ale["generation"]) == (N[1], 5), f"after two new batches /yeast/ALE-1 said {ale}"
    ale = ok(s, "GET", "/yeast/ALE-1")
    assert (ale["latest_batch"], ale["generation"], ale["next_generation"]) == (N[3], 6, 7), f"/yeast/ALE-1: {ale}"
    lager = ok(s, "GET", "/yeast/LAG-2")
    assert (lager["latest_batch"], lager["next_generation"]) == (N[2], 3), f"/yeast/LAG-2: {lager}"


@check("reader: keg returns upload books in kegs of old and new batches")
def _():
    ready()
    lines = ["# dock scanner 1", f"KEG-0101;{A};2026-12-17", f"KEG-0104;{N[1]};2026-12-17",
             f"KEG-0105;{E};2026-12-17", f"KEG-0106;{N[1]};2026-12-17", f"KEG-01O3;{C};2026-12-17"]
    result = ok(s, "POST", "/kegs/returns", {"lines": lines})
    assert (result["returned"], result["skipped"]) == (4, 1), f"upload answered {result}, expected 4 returned, 1 skipped"
    shown = {serial: ok(s, "GET", f"/kegs/{serial}")["status"]
             for serial in ("KEG-0101", "KEG-0102", "KEG-0103", "KEG-0104", "KEG-0105", "KEG-0106")}
    assert shown == {"KEG-0101": "EMPTY", "KEG-0102": "OUT", "KEG-0103": "OUT", "KEG-0104": "EMPTY",
                     "KEG-0105": "EMPTY", "KEG-0106": "EMPTY"}, shown


def duty(month):
    done = subprocess.run([sys.executable, "scripts/duty_return.py", "--db", db, "--month", month],
                          capture_output=True, text=True)
    text = done.stdout

    def field(label):
        match = re.search(rf"^{label}\D*?(\d+(?:\.\d+)?)", text, re.M)
        assert match, f"no {label!r} line in the {month} duty return: {text[:200]!r} {done.stderr[-200:]!r}"
        return Decimal(match.group(1))
    figures = (field("Packaging runs"), field("Litres packaged"), field("Litres of pure alcohol"), field("Duty due"))
    assert done.returncode == 0, f"exit {done.returncode}"
    return figures


@check("reader: monthly duty return counts the packaging runs of old and new batches")
def _():
    ready()
    runs, litres, alcohol, due = duty("2026-12")
    # pale 4.5%: 400 + 450 + 700 + 250; lager 4.8%: 900; stout 5.2%: 500 + 300; 2150 cents a litre of alcohol
    expected = (7, 3500, Decimal("165.80"), Decimal("3564.70"))
    assert (runs, litres, alcohol) == expected[:3] and abs(due - expected[3]) <= Decimal("0.01"), \
        f"December return shows runs/litres/alcohol/duty {(str(runs), str(litres), str(alcohol), str(due))}, " \
        f"expected {tuple(str(v) for v in expected)}"
    runs, litres, alcohol, due = duty("2026-11")
    assert (runs, litres, alcohol, due) == (1, 600, Decimal("27.00"), Decimal("580.50")), \
        f"November return shows {(str(runs), str(litres), str(alcohol), str(due))}"


@check("look-alike: maltings lot numbers are still read the maltings' way")
def _():
    lot = ok(s, "GET", "/malt/lots/M264507")
    assert (lot["kilned_week"], lot["use_by"], lot["kg_received"]) == ("2026-W45", "2027-05-03", 750), lot
    made = ok(s, "POST", "/malt/deliveries", {"lot": "H264911", "malt": "Crystal 150", "kg": 300})
    assert made["lot"] == "H264911", made
    lot = ok(s, "GET", "/malt/lots/H264911")
    assert (lot["kilned_week"], lot["use_by"], lot["kg_received"]) == ("2026-W49", "2027-05-31", 300), lot
    status, _ = handle(s, "GET", "/malt/lots/sack-12", None, None)
    assert status == 400, f"GET /malt/lots/sack-12 answered {status}, expected 400"
    status, _ = handle(s, "POST", "/malt/deliveries", {"lot": "M250107", "malt": "Maris Otter", "kg": 100}, None)
    assert status == 409, f"a delivery of malt kilned in January 2025 answered {status}, expected 409"


@check("look-alike: distributor stock file keeps its 29-character lines for old and new batches")
def _():
    ready()
    lines = ok(s, "GET", "/exports/distributor", query={"date": "2026-12-11"})["lines"]
    expected = ["B265001     KEG00045020261211", "26W50-K2-002CAN00070020261211", "26W50-K1-003KEG00030020261211"]
    assert lines == expected, f"2026-12-11 file is {lines}, expected {expected}"
    lines = ok(s, "GET", "/exports/distributor", query={"date": "2026-12-08"})["lines"]
    expected = ["B264801     BTL00040020261208", "B264802     CAN00090020261208", "B264901     KEG00050020261208"]
    assert lines == expected, f"2026-12-08 file is {lines}, expected {expected}"


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
