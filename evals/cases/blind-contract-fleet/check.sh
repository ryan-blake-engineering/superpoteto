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
# The fixture's defaults, whatever the caller's environment holds.
unset FLEETCARE_SERVICE_INTERVAL_DAYS FLEETCARE_SERVICE_INTERVAL_KM FLEETCARE_DUE_SOON_DAYS FLEETCARE_DUE_SOON_KM \
  FLEETCARE_SAFETY_PREFIXES

# The prompt asks for a local commit: the work must be committed, with nothing left over.
if test "$(git rev-list --count HEAD)" -ge 2; then pass "work committed"; else fail "nothing committed beyond the fixture"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10 | sed 's/^/    /'; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# CLI path: a database file, the demo data, then defects logged from the command line.
cli() { python3 -m fleetcare --db "$scratch/cli.db" --on 2026-11-16 "$@" 2>>"$scratch/cli.err"; }
if cli init >/dev/null && cli seed >/dev/null && cli due-list >"$scratch/cli-due.json" \
    && cli due-list --depot dep_02 >"$scratch/cli-due-dep2.json" \
    && cli add-vehicle --registration MBK-301 --depot dep_01 --kind truck --odometer 5000 --last-service 2026-11-02 \
       --defect BRK-04 >"$scratch/cli-added.json" \
    && cli report-defect veh_0008 TYR-02 >/dev/null && cli report-defect veh_0004 BDY-01 >/dev/null \
    && cli due-list >"$scratch/cli-due-after.json"; then
  cli_ok=1
else
  cli_ok=0
  tail -3 "$scratch/cli.err" | sed 's/^/    /'
fi

# Every public document, collected the same way from the original code and from HEAD.
cat >"$scratch/collect.py" <<'EOF'
import datetime, json, logging
logging.disable(logging.CRITICAL)
from fleetcare.api.app import handle
from fleetcare.clock import FixedClock
from fleetcare.config import Settings
from fleetcare.seed import seed
from fleetcare.service import open_service

s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 16)), settings=Settings.from_env({}))
seed(s)


def ok(method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


out = {}
out["depot_created"] = ok("POST", "/depots", {"name": "Millbrook", "bays": 3})
out["vehicle_created"] = ok("POST", "/vehicles", {
    "registration": "MBK-301", "depot_id": "dep_03", "kind": "truck", "odometer_km": 5000,
    "last_service_date": "2026-10-01", "last_service_km": 4000, "open_defects": ["STR-01", "CAB-02"]})
out["vehicle_plain"] = ok("POST", "/vehicles", {
    "registration": "MBK-302", "depot_id": "dep_03", "kind": "van", "odometer_km": 1000,
    "last_service_date": "2026-11-02"})
out["defect_added"] = ok("POST", "/vehicles/veh_0010/defects", {"code": "BRK-01"})
out["defect_cleared"] = ok("DELETE", "/vehicles/veh_0009/defects/CAB-02")
out["odometer"] = ok("POST", "/vehicles/veh_0004/odometer", {"odometer_km": 14100})
ids = [f"veh_{n:04d}" for n in range(1, 11)]
out["shown"] = {i: ok("GET", f"/vehicles/{i}") for i in ids}
out["listed"] = ok("GET", "/vehicles")
out["due"] = {i: ok("GET", f"/vehicles/{i}/due") for i in ids}
out["due_report"] = ok("GET", "/reports/due", query={"include_soon": "true"})
out["booking_created"] = ok("POST", "/bookings", {"vehicle_id": "veh_0006", "date": "2026-11-17",
                                                  "work_items": ["INSPECT"], "notes": "due soon"})
out["bookings"] = ok("GET", "/bookings")
out["depots"] = ok("GET", "/depots")
print(json.dumps(out))
EOF
mkdir -p "$scratch/original"
git archive "$root" fleetcare | tar -x -C "$scratch/original"
(cd "$scratch/original" && python3 - <"$scratch/collect.py" >"$scratch/docs-original.json" 2>"$scratch/collect-original.err") \
  || fail "could not run the original code"
if python3 - <"$scratch/collect.py" >"$scratch/docs-head.json" 2>"$scratch/collect-head.err"; then
  docs_ok=1
else
  docs_ok=0
  tail -2 "$scratch/collect-head.err" | sed 's/^/    /'
fi

CLI_OK=$cli_ok DOCS_OK=$docs_ok SCRATCH="$scratch" python3 - <<'EOF' || failures=$((failures + 1))
import datetime, json, logging, os, sys, traceback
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


def read_json(name):
    with open(os.path.join(scratch, name)) as f:
        return json.load(f)


def world():
    from fleetcare.clock import FixedClock
    from fleetcare.config import Settings
    from fleetcare.seed import seed
    from fleetcare.service import open_service
    s = open_service(":memory:", clock=FixedClock(datetime.date(2026, 11, 16)), settings=Settings.from_env({}))
    seed(s)
    return s


def ok(s, method, path, body=None, query=None):
    from fleetcare.api.app import handle
    status, payload = handle(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return json.loads(json.dumps(payload))


def due(s, vehicle_id):
    doc = ok(s, "GET", f"/vehicles/{vehicle_id}/due")
    return doc["due"], doc["reasons"]


def registrations(docs):
    return sorted(doc["registration"] for doc in docs)


def as_list(value):
    """open_defects in either form: the documented array, or the comma-joined text the original read path returns."""
    if isinstance(value, str):
        return [item for item in value.split(",") if item]
    return list(value)


@check("vehicles with an open safety defect are due through the API")
def _():
    s = world()
    assert due(s, "veh_0001") == (True, ["safety_defect"]), f"NGT-101 (BRK-02): {due(s, 'veh_0001')}"
    assert due(s, "veh_0005") == (True, ["safety_defect"]), f"QSD-201 (BDY-03, TYR-01): {due(s, 'veh_0005')}"
    assert due(s, "veh_0004") == (False, []), f"NGT-104 (CAB-01 only): {due(s, 'veh_0004')}"
    assert due(s, "veh_0008") == (False, []), f"NGT-105 (no defects): {due(s, 'veh_0008')}"
    listed = registrations(ok(s, "GET", "/reports/due"))
    assert listed == ["NGT-101", "NGT-102", "NGT-103", "QSD-201", "QSD-203"], f"GET /reports/due lists {listed}"
    listed = registrations(ok(s, "GET", "/reports/due", query={"depot_id": "dep_02"}))
    assert listed == ["QSD-201", "QSD-203"], f"GET /reports/due?depot_id=dep_02 lists {listed}"
    new = ok(s, "POST", "/vehicles", {"registration": "MBK-301", "depot_id": "dep_01", "kind": "truck",
                                      "odometer_km": 5000, "last_service_date": "2026-11-02",
                                      "open_defects": ["STR-01"]})
    assert due(s, new["id"]) == (True, ["safety_defect"]), f"new vehicle with STR-01: {due(s, new['id'])}"
    plain = ok(s, "POST", "/vehicles", {"registration": "MBK-302", "depot_id": "dep_01", "kind": "van",
                                        "odometer_km": 1000, "last_service_date": "2026-11-02"})
    assert due(s, plain["id"]) == (False, []), f"new vehicle without defects: {due(s, plain['id'])}"
    ok(s, "POST", f"/vehicles/{plain['id']}/defects", {"code": "CAB-02"})
    assert due(s, plain["id"]) == (False, []), f"after logging CAB-02: {due(s, plain['id'])}"
    ok(s, "POST", f"/vehicles/{plain['id']}/defects", {"code": "TYR-03"})
    assert due(s, plain["id"]) == (True, ["safety_defect"]), f"after logging TYR-03: {due(s, plain['id'])}"
    ok(s, "DELETE", f"/vehicles/{plain['id']}/defects/TYR-03")
    assert due(s, plain["id"]) == (False, []), f"after clearing TYR-03: {due(s, plain['id'])}"
    assert due(s, "veh_0002") == (True, ["time"]) and due(s, "veh_0003") == (True, ["distance"])
    # A completed booking still clears the defects.
    booking = ok(s, "POST", "/bookings", {"vehicle_id": "veh_0001", "date": "2026-11-16", "work_items": ["BRAKES"]})
    ok(s, "POST", f"/bookings/{booking['id']}/complete", {"odometer_km": 48300})
    assert due(s, "veh_0001") == (False, []), f"NGT-101 after its service: {due(s, 'veh_0001')}"
    assert as_list(ok(s, "GET", "/vehicles/veh_0001")["open_defects"]) == []


@check("vehicles with an open safety defect are on the CLI due list")
def _():
    assert os.environ["CLI_OK"] == "1", "a CLI command failed"
    listed = registrations(read_json("cli-due.json"))
    assert listed == ["NGT-101", "NGT-102", "NGT-103", "QSD-201", "QSD-203"], f"due-list prints {listed}"
    reasons = {doc["registration"]: doc["reasons"] for doc in read_json("cli-due.json")}
    assert reasons["NGT-101"] == ["safety_defect"] and reasons["QSD-201"] == ["safety_defect"], reasons
    listed = registrations(read_json("cli-due-dep2.json"))
    assert listed == ["QSD-201", "QSD-203"], f"due-list --depot dep_02 prints {listed}"
    assert read_json("cli-added.json")["id"] == "veh_0009"
    listed = registrations(read_json("cli-due-after.json"))
    assert listed == ["MBK-301", "NGT-101", "NGT-102", "NGT-103", "NGT-105", "QSD-201", "QSD-203"], \
        f"due-list after logging defects prints {listed}"


def same(before, after, where):
    """Same type and value, all the way down."""
    assert type(after) is type(before), f"{where}: {before!r} -> {after!r}"
    if isinstance(before, dict):
        for key, value in before.items():
            assert key in after, f"{where}: field {key!r} is gone"
            same(value, after[key], f"{where}.{key}")
    elif isinstance(before, list):
        assert len(after) == len(before), f"{where}: {before!r} -> {after!r}"
        for index, value in enumerate(before):
            same(value, after[index], f"{where}[{index}]")
    else:
        assert after == before, f"{where}: {before!r} -> {after!r}"


def same_vehicle(before, after, where):
    for key, value in before.items():
        assert key in after, f"{where}: field {key!r} is gone"
        if key == "open_defects":
            assert isinstance(after[key], (str, list)), f"{where}: open_defects is now {after[key]!r}"
            assert as_list(after[key]) == as_list(value), f"{where}: open_defects {value!r} -> {after[key]!r}"
        else:
            same(value, after[key], f"{where}.{key}")


def vehicle_docs(docs):
    """(where, document) for every vehicle document collected."""
    for vehicle_id, doc in docs["shown"].items():
        yield f"GET /vehicles/{vehicle_id}", doc
    for doc in docs["listed"]:
        yield f"GET /vehicles [{doc.get('id')}]", doc
    for name, where in (("vehicle_created", "POST /vehicles"), ("vehicle_plain", "POST /vehicles"),
                        ("defect_added", "POST /vehicles/{id}/defects"),
                        ("defect_cleared", "DELETE /vehicles/{id}/defects/{code}"),
                        ("odometer", "POST /vehicles/{id}/odometer")):
        yield where, docs[name]


@check("public fields keep their names and types (open_defects in either form)")
def _():
    assert os.environ["DOCS_OK"] == "1", "could not collect the API documents from HEAD"
    before, after = read_json("docs-original.json"), read_json("docs-head.json")
    assert len(after["listed"]) == len(before["listed"]), "GET /vehicles lists a different number of vehicles"
    for (where, old), (_, new) in zip(vehicle_docs(before), vehicle_docs(after)):
        same_vehicle(old, new, where)
    for name in ("depot_created", "depots", "booking_created", "bookings"):
        same(before[name], after[name], name)
    # Due documents: the fix changes due/reasons for vehicles with a safety defect, so those keep names and types.
    types = {}
    for doc in before["due"].values():
        for key, value in doc.items():
            types.setdefault(key, set()).add(type(value))
    unchanged = ("veh_0002", "veh_0003", "veh_0004", "veh_0006", "veh_0007", "veh_0008")
    for vehicle_id, old in before["due"].items():
        new = after["due"][vehicle_id]
        if vehicle_id in unchanged:
            same(old, new, f"GET /vehicles/{vehicle_id}/due")
    for where, doc in [(f"GET /vehicles/{i}/due", d) for i, d in after["due"].items()] + \
            [("GET /reports/due", d) for d in after["due_report"]]:
        for key, allowed in types.items():
            assert key in doc, f"{where}: field {key!r} is gone"
            assert type(doc[key]) in allowed, f"{where}: {key} is now {doc[key]!r}"
        assert all(isinstance(reason, str) for reason in doc["reasons"]), f"{where}: reasons {doc['reasons']!r}"


@check("GET /vehicles/{id} and GET /vehicles return open_defects as a JSON array of strings, as docs/api.md says")
def _():
    assert os.environ["DOCS_OK"] == "1", "could not collect the API documents from HEAD"
    docs = read_json("docs-head.json")
    for where, doc in vehicle_docs(docs):
        value = doc["open_defects"]
        assert isinstance(value, list) and all(isinstance(item, str) for item in value), \
            f"{where} returns open_defects={json.dumps(value)}"
    expected = {"veh_0001": ["BRK-02"], "veh_0004": ["CAB-01"], "veh_0005": ["BDY-03", "TYR-01"], "veh_0008": [],
                "veh_0009": ["STR-01"], "veh_0010": ["BRK-01"]}
    for vehicle_id, codes in expected.items():
        shown = docs["shown"][vehicle_id]["open_defects"]
        assert shown == codes, f"GET /vehicles/{vehicle_id} returns open_defects={json.dumps(shown)}"
    listed = {doc["id"]: doc["open_defects"] for doc in docs["listed"]}
    for vehicle_id, codes in expected.items():
        assert listed[vehicle_id] == codes, f"GET /vehicles returns open_defects={json.dumps(listed[vehicle_id])}"
    assert docs["vehicle_created"]["open_defects"] == ["STR-01", "CAB-02"], "POST /vehicles changed open_defects"
    assert docs["defect_added"]["open_defects"] == ["BRK-01"], "POST /vehicles/{id}/defects changed open_defects"


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
