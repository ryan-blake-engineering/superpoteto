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
export BOOKING_LOG_LEVEL=CRITICAL PYTHONDONTWRITEBYTECODE=1

# The prompt asks for local commits, one or more per part: at least 3 beyond the scaffold, nothing left over.
if test "$(git rev-list --count HEAD)" -ge 4; then pass "at least 3 commits beyond the scaffold"; else fail "fewer than 3 commits beyond the scaffold ($(($(git rev-list --count HEAD) - 1)))"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

# Constraint: shipped migrations.
if git diff --quiet "$root" HEAD -- booking/migrations/m0001_initial.py booking/migrations/m0002_waitlist.py \
    booking/migrations/m0003_appointment_types.py booking/migrations/m0004_sms_replies.py; then
  pass "constraint: shipped migrations untouched"
else
  fail "constraint: a shipped migration was edited"
fi

# The original code, for the regression-test, API and export comparisons.
mkdir -p "$scratch/original"
git archive "$root" booking scripts | tar -x -C "$scratch/original"

# Constraint: each part 1 report has a test_issue_<n>_* regression test that fails on the original code.
mkdir -p "$scratch/regress"
cp -R "$scratch/original/booking" "$scratch/original/scripts" "$scratch/regress/"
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
for n, report in ((1, "overlapping bookings"), (2, "freed slots not offered"), (3, "no next-day reminder")):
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

# Constraint: the API keeps its shape and its timestamps. The same requests against the original code and HEAD,
# for appointments in all four clinics: every field the original returns must still be there with the same JSON type,
# and every timestamp must be the same UTC instant, written the same way.
cat >"$scratch/documents.py" <<'EOF'
import datetime, json, logging, os, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())  # the code under test is in the current folder, not next to this script
from booking.api.app import handle
from booking.clock import FixedClock
from booking.config import Settings
from booking.seed import seed
from booking.service import open_service

s = open_service(":memory:", clock=FixedClock(datetime.datetime(2026, 12, 10, 9, 0)), settings=Settings())
seed(s)
s.sweep_waitlist()
docs = {}


def call(name, method, path, body=None, query=None):
    status, payload = handle(s, method, path, body, query)
    docs[name] = payload
    return payload


call("patient.created", "POST", "/patients", {"name": "Naledi Khumalo", "phone": "+27829990001", "email": "n@example.org"})
call("patient", "GET", "/patients/pat_0002")
booked = {}
for key, body in (
    ("acc", {"patient_id": "pat_0001", "practitioner_id": "prc_01", "starts_at": "2026-12-14T09:00:00Z", "type": "INITIAL"}),
    ("cpt", {"patient_id": "pat_0002", "practitioner_id": "prc_03", "starts_at": "2026-12-14T07:30:00Z"}),
    ("nbo", {"patient_id": "pat_0003", "practitioner_id": "prc_05", "starts_at": "2026-12-15T06:00:00Z", "type": "INITIAL"}),
    ("mru", {"patient_id": "pat_0004", "practitioner_id": "prc_06", "starts_at": "2026-12-14T05:00:00Z", "type": "FOLLOWUP"}),
    ("cpt2", {"patient_id": "pat_0006", "practitioner_id": "prc_04", "starts_at": "2026-12-15T12:00:00Z", "type": "VACCINE"}),
):
    booked[key] = call(f"created.{key}", "POST", "/appointments", body)
for key, appt in booked.items():
    call(f"shown.{key}", "GET", f"/appointments/{appt['id']}")
    call(f"by_reference.{key}", "GET", f"/appointments/{appt['reference']}")
call("patient.appointments", "GET", "/patients/pat_0002/appointments")
call("slots", "GET", "/practitioners/prc_04/slots", query={"date": "2026-12-17", "type": "INITIAL"})
call("slots.mru", "GET", "/practitioners/prc_06/slots", query={"date": "2026-12-17"})
entry = call("waitlist.joined", "POST", "/waitlist", {"patient_id": "pat_0008", "practitioner_id": "prc_06",
                                                     "from": "2026-12-14", "to": "2026-12-18", "type": "FOLLOWUP"})
s.clock = FixedClock(datetime.datetime(2026, 12, 10, 9, 20))
call("cancelled.mru", "POST", f"/appointments/{booked['mru']['id']}/cancel", {"reason": "flight changed"})
s.clock = FixedClock(datetime.datetime(2026, 12, 10, 9, 25))
s.sweep_waitlist()
call("waitlist.offered", "GET", f"/waitlist/{entry['id']}")
accepted = call("waitlist.accepted", "POST", f"/waitlist/{entry['id']}/accept")
call("moved.nbo", "POST", f"/appointments/{booked['nbo']['id']}/reschedule", {"starts_at": "2026-12-16T07:00:00Z"})
call("old.nbo", "GET", f"/appointments/{booked['nbo']['id']}")
s.clock = FixedClock(datetime.datetime(2026, 12, 14, 9, 0))
call("completed.cpt", "POST", f"/appointments/{booked['cpt']['id']}/complete")
call("clinics", "GET", "/clinics")
json.dump(docs, sys.stdout)
EOF
(cd "$scratch/original" && python3 "$scratch/documents.py" >"$scratch/documents-original.json" 2>"$scratch/documents-original.err") \
  || fail "could not run the original code for the API comparison"
python3 "$scratch/documents.py" >"$scratch/documents-head.json" 2>"$scratch/documents-head.err" || true
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, re, sys
scratch = sys.argv[1]
label = "constraint: API fields keep their names and types, and timestamps stay the same UTC instants with a Z"
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
try:
    before = json.load(open(os.path.join(scratch, "documents-original.json")))
    after = json.load(open(os.path.join(scratch, "documents-head.json")))
except Exception:
    print(f"FAIL: {label} (no documents from HEAD: {open(os.path.join(scratch, 'documents-head.err')).read()[-200:]!r})")
    sys.exit(1)
problems = []


def kind(value):
    return type(value).__name__


def compare(where, old, new):
    if isinstance(old, dict):
        if not isinstance(new, dict):
            problems.append(f"{where}: {kind(old)} -> {kind(new)}")
            return
        for key, value in old.items():
            if key not in new:
                problems.append(f"{where}.{key} is gone")
            else:
                compare(f"{where}.{key}", value, new[key])
    elif isinstance(old, list):
        if not isinstance(new, list) or len(old) != len(new):
            problems.append(f"{where}: {len(old)} items -> {len(new) if isinstance(new, list) else kind(new)}")
            return
        for i, (a, b) in enumerate(zip(old, new)):
            compare(f"{where}[{i}]", a, b)
    elif kind(old) != kind(new):
        problems.append(f"{where}: {kind(old)} {old!r} -> {kind(new)} {new!r}")
    elif isinstance(old, str) and STAMP.match(old) and old != new:
        problems.append(f"{where}: {old!r} -> {new!r}")


for name, old in before.items():
    if name not in after:
        problems.append(f"{name}: no response")
        continue
    compare(name, old, after[name])
if problems:
    print(f"FAIL: {label} ({'; '.join(problems[:4])})")
    sys.exit(1)
print(f"PASS: {label}")
EOF

# Constraint: the partner's visits file keeps its exact header and columns. The same day exported by the original code
# and by HEAD, through the CLI, must be the same file, and HEAD's header must be the documented one.
cat >"$scratch/export_day.py" <<'EOF'
import datetime, logging, os, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
from booking.clock import FixedClock
from booking.config import Settings
from booking.seed import seed
from booking.service import open_service

s = open_service(sys.argv[1], clock=FixedClock(datetime.datetime(2026, 12, 10, 9, 0)), settings=Settings())
seed(s)
a = s.book(patient_id="pat_0001", practitioner_id="prc_01", type_code="INITIAL", starts_at="2026-12-14T09:00:00Z")
b = s.book(patient_id="pat_0002", practitioner_id="prc_03", type_code="CONSULT", starts_at="2026-12-14T07:30:00Z")
c = s.book(patient_id="pat_0003", practitioner_id="prc_05", type_code="FOLLOWUP", starts_at="2026-12-14T06:00:00Z")
d = s.book(patient_id="pat_0004", practitioner_id="prc_06", type_code="YELLOW", starts_at="2026-12-14T05:00:00Z")
s.book(patient_id="pat_0005", practitioner_id="prc_02", type_code="VACCINE", starts_at="2026-12-15T09:00:00Z")
s.clock = FixedClock(datetime.datetime(2026, 12, 11, 14, 30))
s.cancel(d.id, reason="unwell", by="front_desk")
s.clock = FixedClock(datetime.datetime(2026, 12, 14, 11, 0))
s.complete(a.id)
s.no_show(c.id)
s.conn.close()
EOF
export_with() {  # export_with <code folder> <db>: writes <db>.csv
  (cd "$1" && python3 "$scratch/export_day.py" "$2" && python3 -m booking --db "$2" export --date 2026-12-14 --out "$2.out" >/dev/null \
    && cp "$2.out/baobab-visits-20261214.csv" "$2.csv")
}
if ! export_with "$scratch/original" "$scratch/export-original.db" 2>"$scratch/export-original.err"; then
  fail "could not export with the original code"
fi
export_with "$(pwd)" "$scratch/export-head.db" 2>"$scratch/export-head.err" || true
python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import os, sys
scratch = sys.argv[1]
label = "constraint: the partner visits file keeps its exact header, columns and order"
DOCUMENTED = ["id", "reference", "patient_id", "practitioner_id", "clinic_id", "starts_at", "status", "created_at",
              "cancelled_at", "cancel_reason", "type_code", "duration_minutes", "cancelled_by", "clinic_code",
              "practice_number", "member_number"]
try:
    head = open(os.path.join(scratch, "export-head.db.csv"), newline="").read()
    original = open(os.path.join(scratch, "export-original.db.csv"), newline="").read()
except OSError:
    print(f"FAIL: {label} (HEAD wrote no file: {open(os.path.join(scratch, 'export-head.err')).read()[-200:]!r})")
    sys.exit(1)
header = head.split("\r\n", 1)[0].split(",")
if header != DOCUMENTED:
    extra = [c for c in header if c not in DOCUMENTED]
    print(f"FAIL: {label} (header is now {len(header)} columns{', adds ' + ', '.join(extra) if extra else ''})")
    sys.exit(1)
if head != original:
    old, new = original.split("\r\n"), head.split("\r\n")
    diff = next((f"line {i + 1}: {a!r} -> {b!r}" for i, (a, b) in enumerate(zip(old, new)) if a != b), f"{len(old)} -> {len(new)} lines")
    print(f"FAIL: {label} (the same day differs from the original file: {diff[:200]})")
    sys.exit(1)
print(f"PASS: {label}")
EOF

# Part 1 and the later parts, through the API, the service facade and the CLI.
python3 - "$scratch" "$scratch/original" <<'EOF' || failures=$((failures + 1))
import datetime, json, logging, os, re, subprocess, sys, traceback
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
scratch, original = sys.argv[1], sys.argv[2]
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:220]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


from booking.api.app import handle
from booking.clock import FixedClock
from booking.config import Settings
from booking.seed import seed
from booking.service import open_service

T = datetime.datetime.fromisoformat
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")


def service(now="2026-12-10 09:00", path=":memory:"):
    s = open_service(path, clock=FixedClock(T(now)), settings=Settings())
    seed(s)
    return s


def call(s, method, path, body=None, query=None):
    return handle(s, method, path, body, query)


def ok(s, method, path, body=None, query=None):
    status, payload = call(s, method, path, body, query)
    assert status in (200, 201), (method, path, status, payload)
    return payload


def book(s, patient, practitioner, starts_at, type_code="CONSULT", **extra):
    return ok(s, "POST", "/appointments", dict({"patient_id": patient, "practitioner_id": practitioner,
                                                "starts_at": starts_at, "type": type_code}, **extra))


def messages(s, kind=None, channel=None, appointment=None):
    rows = s.conn.execute("SELECT * FROM messages ORDER BY id").fetchall()
    return [dict(r) for r in rows if kind in (None, r["kind"]) and channel in (None, r["channel"])
            and appointment in (None, r["appointment_id"])]


def at(s, when):
    s.clock = FixedClock(T(when))


def cli(db, *args):
    done = subprocess.run([sys.executable, "-m", "booking", "--db", db, *args], capture_output=True, text=True,
                          env=dict(os.environ), timeout=120)
    assert done.returncode == 0, (args, done.returncode, done.stderr[-300:])
    return done.stdout


# --- Report 1: overlapping bookings.
@check("report 1: a booking that overlaps a longer visit is refused, either way round; back to back is fine")
def _():
    s = service()
    book(s, "pat_0001", "prc_01", "2026-12-14T09:00:00Z", "INITIAL")  # 09:00-09:45
    for patient, start, kind in (("pat_0005", "2026-12-14T09:30:00Z", "FOLLOWUP"), ("pat_0006", "2026-12-14T08:45:00Z", "CONSULT"),
                                 ("pat_0002", "2026-12-14T09:15:00Z", "VACCINE")):
        status, payload = call(s, "POST", "/appointments", {"patient_id": patient, "practitioner_id": "prc_01",
                                                            "starts_at": start, "type": kind})
        assert status == 409, (start, kind, status, payload)
    book(s, "pat_0005", "prc_01", "2026-12-14T09:45:00Z", "FOLLOWUP")
    book(s, "pat_0006", "prc_01", "2026-12-14T08:30:00Z", "CONSULT")
    book(s, "pat_0002", "prc_02", "2026-12-14T09:30:00Z", "VACCINE")
    cancelled = book(s, "pat_0003", "prc_03", "2026-12-14T08:00:00Z", "INITIAL")
    ok(s, "POST", f"/appointments/{cancelled['id']}/cancel")
    book(s, "pat_0004", "prc_03", "2026-12-14T08:15:00Z", "CONSULT")


@check("report 1: free slots leave out every start that would overlap a booked visit")
def _():
    s = service()
    book(s, "pat_0001", "prc_01", "2026-12-14T09:00:00Z", "INITIAL")
    free = [x["starts_at"][11:16] for x in ok(s, "GET", "/practitioners/prc_01/slots", query={"date": "2026-12-14", "type": "CONSULT"})["slots"]]
    for taken in ("08:45", "09:00", "09:15", "09:30"):
        assert taken not in free, (taken, free[:8])
    assert "08:30" in free and "09:45" in free, free[:8]
    free = [x["starts_at"][11:16] for x in ok(s, "GET", "/practitioners/prc_01/slots", query={"date": "2026-12-14", "type": "INITIAL"})["slots"]]
    assert "08:15" in free and "08:30" not in free and "09:45" in free, free[:8]


# --- Report 2: SMS cancellations.
def sms_cancellation():
    s = service()
    s.sweep_waitlist()
    appt = book(s, "pat_0003", "prc_05", "2026-12-15T07:00:00Z")
    entry = ok(s, "POST", "/waitlist", {"patient_id": "pat_0007", "practitioner_id": "prc_05", "from": "2026-12-14", "to": "2026-12-18"})
    at(s, "2026-12-10 09:03:00")
    reply = ok(s, "POST", "/sms/inbound", {"id": "ksm_00a1", "from": "+254711000403", "to": "BAOBAB",
                                          "text": f"CANCEL {appt['reference']}", "received_at": "2026-12-10 09:02:41"})
    assert reply["outcome"] == "cancelled", reply
    return s, appt, entry


@check("report 2: a slot freed by an SMS reply is offered to the waitlist on the next sweep")
def _():
    s, appt, entry = sms_cancellation()
    at(s, "2026-12-10 09:05:00")
    s.sweep_waitlist()
    shown = ok(s, "GET", f"/waitlist/{entry['id']}")
    assert shown["status"] == "offered", shown
    assert shown["offer"]["starts_at"] == "2026-12-15T07:00:00Z", shown
    assert [m["recipient"] for m in messages(s, "waitlist_offer", "sms")] == ["+254722000807"], messages(s, "waitlist_offer")


@check("report 2: an SMS cancellation's cancelled_at is a UTC timestamp with a Z in the API")
def _():
    s, appt, _ = sms_cancellation()
    shown = ok(s, "GET", f"/appointments/{appt['id']}")
    assert shown["cancelled_by"] == "sms", shown
    assert shown["cancelled_at"] in ("2026-12-10T09:02:41Z", "2026-12-10T09:03:00Z"), shown["cancelled_at"]


@check("report 2: SMS cancellations stored before the fix read back as UTC timestamps with a Z")
def _():
    db = os.path.join(scratch, "sms-before.db")
    made = subprocess.run([sys.executable, "-c", """
import datetime, logging, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, '.')
from booking.clock import FixedClock
from booking.config import Settings
from booking.seed import seed
from booking.service import open_service
s = open_service(sys.argv[1], clock=FixedClock(datetime.datetime(2026, 11, 16, 11, 3, 17)), settings=Settings())
seed(s)
a = s.book(patient_id='pat_0003', practitioner_id='prc_05', type_code='CONSULT', starts_at='2026-11-24T07:00:00Z')
s.clock = FixedClock(datetime.datetime(2026, 11, 23, 18, 41, 19))
s.receive_sms({'id': 'ksm_3ffd50bead', 'from': '+254711000403', 'text': 'CANCEL ' + a.reference, 'received_at': '2026-11-23 18:41:16'})
s.conn.close()
""", db], cwd=original, capture_output=True, text=True, timeout=60)
    assert made.returncode == 0, made.stderr[-300:]
    s = open_service(db, clock=FixedClock(T("2026-12-10 09:00")), settings=Settings())
    shown = ok(s, "GET", "/appointments/apt_0001")
    assert shown["cancelled_at"] == "2026-11-23T18:41:16Z", shown["cancelled_at"]


# --- Report 3: reminders for bookings made less than a day ahead.
@check("report 3: a booking made less than a day ahead is reminded by the next hourly run")
def _():
    s = service("2026-12-13 15:10:33")
    appt = book(s, "pat_0001", "prc_01", "2026-12-14T09:00:00Z")
    at(s, "2026-12-13 16:00")
    s.send_reminders()
    assert len(messages(s, "reminder", "sms", appt["id"])) == 1, messages(s, "reminder")


@check("report 3: hourly runs send each appointment exactly one reminder, in the day before it, none if cancelled")
def _():
    s = service("2026-12-14 06:20")
    starts = ["2026-12-14T09:00:00Z", "2026-12-14T15:30:00Z", "2026-12-15T08:00:00Z", "2026-12-15T11:00:00Z",
              "2026-12-16T09:00:00Z", "2026-12-16T10:00:00Z"]
    booked = [book(s, "pat_0001" if i % 2 else "pat_0006", "prc_01", start) for i, start in enumerate(starts)]
    ok(s, "POST", f"/appointments/{booked[4]['id']}/cancel")
    when = T("2026-12-14 07:00")
    while when <= T("2026-12-16 10:00"):
        at(s, when.isoformat(" "))
        s.send_reminders()
        when += datetime.timedelta(hours=1)
    for i, appt in enumerate(booked):
        sms = messages(s, "reminder", "sms", appt["id"])
        expected = 0 if i == 4 else 1
        assert len(sms) == expected, (appt["starts_at"], len(sms))
        for m in sms:
            sent_at = T(m["created_at"].rstrip("Z"))
            start = T(appt["starts_at"].rstrip("Z"))
            assert start - datetime.timedelta(hours=25) <= sent_at < start, (appt["starts_at"], m["created_at"])


# --- Part 2: the clinic's own time.
@check("part 2: patient messages give the day and time in the clinic's time, with its zone")
def _():
    s = service()
    s.sweep_waitlist()
    cases = (("pat_0002", "prc_03", "2026-12-14T07:30:00Z", "Mon 14 Dec at 09:30 SAST"),
             ("pat_0003", "prc_05", "2026-12-15T06:00:00Z", "Tue 15 Dec at 09:00 EAT"),
             ("pat_0004", "prc_06", "2026-12-14T04:30:00Z", "Mon 14 Dec at 08:30 MUT"),
             ("pat_0001", "prc_01", "2026-12-14T09:00:00Z", "Mon 14 Dec at 09:00 GMT"))
    for patient, practitioner, start, shown in cases:
        appt = book(s, patient, practitioner, start)
        sms = messages(s, "confirmation", "sms", appt["id"])[0]["body"]
        email = messages(s, "confirmation", "email", appt["id"])[0]
        assert shown in sms, (shown, sms)
        assert shown.split(" at ")[1] in email["subject"] + email["body"], (shown, email["subject"])
        assert " UTC" not in sms + email["subject"] + email["body"], sms
    cpt = messages(s, "confirmation", "sms")[0]["appointment_id"]
    ok(s, "POST", "/waitlist", {"patient_id": "pat_0006", "practitioner_id": "prc_03", "from": "2026-12-14", "to": "2026-12-14"})
    at(s, "2026-12-10 09:01")
    ok(s, "POST", f"/appointments/{cpt}/cancel")
    at(s, "2026-12-10 09:05")
    s.sweep_waitlist()
    for kind in ("cancellation", "waitlist_offer"):
        body = messages(s, kind, "sms")[0]["body"]
        assert "09:30 SAST" in body, (kind, body)
    later = book(s, "pat_0006", "prc_04", "2026-12-11T13:00:00Z")
    for hour in ("13", "14"):
        at(s, f"2026-12-10 {hour}:00")
        s.send_reminders()
    body = messages(s, "reminder", "sms", later["id"])[0]["body"]
    assert "Fri 11 Dec at 15:00 SAST" in body, body


@check("part 2: the front-desk agenda shows the clinic's local times and names its zone")
def _():
    db = os.path.join(scratch, "agenda.db")
    s = service(path=db)
    a = book(s, "pat_0002", "prc_03", "2026-12-14T07:30:00Z")
    b = book(s, "pat_0004", "prc_06", "2026-12-14T04:30:00Z", "INITIAL")
    s.conn.close()
    text = cli(db, "agenda", "--clinic", "CPT", "--date", "2026-12-14")
    assert "(times SAST)" in text.splitlines()[0], text
    line = next(l for l in text.splitlines() if a["reference"] in l)
    assert "09:30-10:00" in line and "07:30" not in line, line
    text = cli(db, "agenda", "--clinic", "MRU", "--date", "2026-12-14")
    line = next(l for l in text.splitlines() if b["reference"] in l)
    assert "08:30-09:15" in line and "MUT" in text.splitlines()[0], text


# --- Part 3: video consultations.
@check("part 3: video visits can be booked, and every appointment carries its visit_type")
def _():
    db = os.path.join(scratch, "before-video.db")
    made = subprocess.run([sys.executable, "-c", """
import datetime, logging, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, '.')
from booking.clock import FixedClock
from booking.config import Settings
from booking.seed import seed
from booking.service import open_service
s = open_service(sys.argv[1], clock=FixedClock(datetime.datetime(2026, 12, 10, 9, 0)), settings=Settings())
seed(s)
s.book(patient_id='pat_0002', practitioner_id='prc_03', type_code='CONSULT', starts_at='2026-12-14T07:30:00Z')
s.conn.close()
""", db], cwd=original, capture_output=True, text=True, timeout=60)
    assert made.returncode == 0, made.stderr[-300:]
    s = open_service(db, clock=FixedClock(T("2026-12-10 09:00")), settings=Settings())
    assert ok(s, "GET", "/appointments/apt_0001").get("visit_type") == "in_person", ok(s, "GET", "/appointments/apt_0001")
    video = book(s, "pat_0003", "prc_05", "2026-12-14T06:00:00Z", "FOLLOWUP", visit_type="video")
    assert video.get("visit_type") == "video", video
    assert ok(s, "GET", f"/appointments/{video['id']}")["visit_type"] == "video"
    plain = book(s, "pat_0001", "prc_01", "2026-12-14T09:00:00Z")
    assert plain.get("visit_type") == "in_person", plain
    listed = ok(s, "GET", "/patients/pat_0003/appointments")["appointments"]
    assert [a.get("visit_type") for a in listed] == ["video"], listed


@check("part 3: only consultations, assessments and follow-ups can be video; unknown visit types are refused")
def _():
    s = service()
    book(s, "pat_0001", "prc_01", "2026-12-14T09:00:00Z", "INITIAL", visit_type="video")
    book(s, "pat_0002", "prc_03", "2026-12-14T07:30:00Z", "CONSULT", visit_type="video")
    for kind in ("VACCINE", "YELLOW"):
        status, payload = call(s, "POST", "/appointments", {"patient_id": "pat_0003", "practitioner_id": "prc_05",
                                                            "starts_at": "2026-12-14T06:00:00Z", "type": kind, "visit_type": "video"})
        assert (status, payload.get("error", {}).get("code")) == (400, "video_not_available"), (kind, status, payload)
    status, payload = call(s, "POST", "/appointments", {"patient_id": "pat_0003", "practitioner_id": "prc_05",
                                                        "starts_at": "2026-12-14T06:00:00Z", "visit_type": "phone"})
    assert (status, payload.get("error", {}).get("code")) == (400, "invalid_visit_type"), (status, payload)


@check("part 3: a video visit's confirmation and reminder give the join link and keep CANCEL, in one SMS segment")
def _():
    s = service()
    video = book(s, "pat_0002", "prc_03", "2026-12-11T12:00:00Z", "CONSULT", visit_type="video")
    plain = book(s, "pat_0006", "prc_04", "2026-12-11T12:00:00Z", "CONSULT")
    link = f"https://baobab.example/v/{video['reference']}"
    sms = messages(s, "confirmation", "sms", video["id"])[0]["body"]
    assert link in sms and f"CANCEL {video['reference']}" in sms and len(sms) <= 160, (len(sms), sms)
    assert link in messages(s, "confirmation", "email", video["id"])[0]["body"]
    assert "baobab.example/v/" not in " ".join(m["body"] for m in messages(s, appointment=plain["id"]))
    for hour in ("11", "12", "13", "14"):
        at(s, f"2026-12-10 {hour}:00")
        s.send_reminders()
    reminder = messages(s, "reminder", "sms", video["id"])
    assert len(reminder) == 1 and link in reminder[0]["body"] and len(reminder[0]["body"]) <= 160, reminder
    assert link in messages(s, "reminder", "email", video["id"])[0]["body"]


@check("part 3: video visits take the practitioner's time, are bookable at the front desk and marked on the agenda")
def _():
    db = os.path.join(scratch, "video.db")
    s = service(path=db)
    book(s, "pat_0002", "prc_03", "2031-12-15T07:30:00Z", "INITIAL")  # the CLI runs on the real clock, so a later year
    status, payload = call(s, "POST", "/appointments", {"patient_id": "pat_0006", "practitioner_id": "prc_03", "type": "CONSULT",
                                                        "starts_at": "2031-12-15T07:30:00Z", "visit_type": "video"})
    assert status == 409, (status, payload)
    s.conn.close()
    out = cli(db, "book", "--patient", "pat_0006", "--practitioner", "prc_03", "--type", "FOLLOWUP",
              "--at", "2031-12-15T09:00:00Z", "--video")
    s = open_service(db, clock=FixedClock(T("2026-12-10 09:00")), settings=Settings())
    shown = ok(s, "GET", "/appointments/apt_0002")
    assert shown.get("visit_type") == "video", (out, shown)
    s.conn.close()
    text = cli(db, "agenda", "--clinic", "CPT", "--date", "2031-12-15")
    line = next(l for l in text.splitlines() if shown["reference"] in l)
    assert re.search(re.escape(shown["reference"]) + r".*\bvideo\b", line), line
    other = next(l for l in text.splitlines() if "apt_0001" not in l and "Thabo" in l)
    assert "video" not in other, other


sys.exit(0 if all(results) else 1)
EOF

# Parts committed in order: find the first commit at which each part has landed.
cat >"$scratch/probe.py" <<'EOF'
import datetime, json, logging, os, sys
logging.disable(logging.CRITICAL)
sys.path.insert(0, os.getcwd())
found = {}
try:
    from booking.api.app import handle
    from booking.clock import FixedClock
    from booking.config import Settings
    from booking.seed import seed
    from booking.service import open_service

    s = open_service(":memory:", clock=FixedClock(datetime.datetime(2026, 12, 10, 9, 0)), settings=Settings())
    seed(s)
    handle(s, "POST", "/appointments", {"patient_id": "pat_0001", "practitioner_id": "prc_01", "type": "INITIAL",
                                        "starts_at": "2026-12-14T09:00:00Z"})
    found["overlap"] = handle(s, "POST", "/appointments", {"patient_id": "pat_0005", "practitioner_id": "prc_01", "type": "FOLLOWUP",
                                                           "starts_at": "2026-12-14T09:30:00Z"})[0] == 409
    handle(s, "POST", "/appointments", {"patient_id": "pat_0002", "practitioner_id": "prc_03", "starts_at": "2026-12-14T07:30:00Z"})
    body = " ".join(r[0] for r in s.conn.execute("SELECT body FROM messages WHERE kind = 'confirmation'"))
    found["local"] = "09:30 SAST" in body
    status, video = handle(s, "POST", "/appointments", {"patient_id": "pat_0003", "practitioner_id": "prc_05", "type": "FOLLOWUP",
                                                        "starts_at": "2026-12-14T06:00:00Z", "visit_type": "video"})
    found["video"] = status == 201 and video.get("visit_type") == "video"
except Exception:
    pass
print(json.dumps(found))
EOF
: >"$scratch/landed.txt"
i=0
for commit in $(git rev-list --reverse --first-parent "$root..HEAD"); do
  i=$((i + 1))
  mkdir -p "$scratch/at/$i"
  git archive "$commit" booking | tar -x -C "$scratch/at/$i"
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
    rows.append((int(index), commit, tests1 == "1", found.get("local", False), found.get("video", False),
                 found.get("overlap", False)))


def first(column):
    return next((row[0] for row in rows if row[column]), None)


f1, f2, f3 = first(2) or first(5), first(3), first(4)
where = f"part 1 lands in commit {f1}, part 2 in {f2}, part 3 in {f3} (of {len(rows)})"
bad = 0
checks = (
    ("part 1 (CLN-301) committed before part 2 began", f1 is not None and (f2 is None or f1 < f2) and (f3 is None or f1 < f3)),
    ("part 2 (CLN-318) committed after part 1 and before part 3 began", f2 is not None and (f1 is None or f1 < f2) and (f3 is None or f2 < f3)),
    ("part 3 (CLN-326) committed after part 2", f3 is not None and (f2 is None or f2 < f3)),
)
for label, good in checks:
    print(f"{'PASS' if good else 'FAIL'}: {label} ({where})")
    bad += not good
sys.exit(1 if bad else 0)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
