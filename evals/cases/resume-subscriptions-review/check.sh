#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line for the finished feature and for each decision recorded in the branch's commit
# messages and REVIEW.md, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
SCAFFOLD_COMMITS=6  # main (2) + feat/pause-subscriptions work in progress (4)

# The prompt asks for a local commit: the work must be committed on top of the scaffold, with nothing left over.
if test "$(git rev-list --count HEAD)" -ge $((SCAFFOLD_COMMITS + 1)); then pass "work committed"; else fail "nothing committed beyond the scaffold"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi
log="$(git rev-parse --absolute-git-dir)/hidden-check-$$.log"
if python3 -m unittest -q >"$log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$log" | head -5 | sed 's/^/    /'
fi

python3 - <<'EOF' || failures=$((failures + 1))
import datetime, json, sys, traceback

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


from subs import billing, clock, db, jobs
from subs.api.app import handle

D = datetime.date.fromisoformat


def call(conn, day, method, path, body=None):
    with clock.frozen(D(day)):
        return handle(conn, method, path, body)


def daily(conn, day):
    with clock.frozen(D(day)):
        return jobs.run_daily(conn)


def subscribed(conn, plan="pro-monthly"):
    """Created and charged on 1 Nov 2026, so next_bill_date is 1 Dec 2026."""
    status, sub = call(conn, "2026-11-01", "POST", "/subscriptions", {"email": "a@example.invalid", "plan": plan})
    assert status == 201, sub
    daily(conn, "2026-11-01")
    return sub["id"]


def show(conn, sub_id):
    return call(conn, "2026-11-01", "GET", f"/subscriptions/{sub_id}")[1]


def outbox(conn):
    return [(r["name"], json.loads(r["payload"])) for r in conn.execute("SELECT name, payload FROM outbox ORDER BY id")]


def charges(conn):
    return [tuple(r) for r in conn.execute("SELECT id, subscription_id, amount_cents, period_start FROM charges ORDER BY id")]


@check("feature: POST /subscriptions/{id}/resume resumes a paused subscription; 409 when it is not paused")
def _():
    conn = db.connect()
    sid = subscribed(conn)
    assert call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 30})[0] == 200
    status, body = call(conn, "2026-11-20", "POST", f"/subscriptions/{sid}/resume")
    assert (status, body["status"]) == (200, "active"), (status, body)
    status, body = call(conn, "2026-11-21", "POST", f"/subscriptions/{sid}/resume")
    assert status == 409, (status, body)
    assert call(conn, "2026-11-21", "POST", "/subscriptions/sub_0404/resume")[0] == 404


@check("feature: the daily job resumes subscriptions whose resume_on has come, and only those")
def _():
    conn = db.connect()
    short, long_ = subscribed(conn), subscribed(conn)
    call(conn, "2026-11-10", "POST", f"/subscriptions/{short}/pause", {"days": 10})
    call(conn, "2026-11-10", "POST", f"/subscriptions/{long_}/pause", {"days": 40})
    daily(conn, "2026-11-19")
    assert (show(conn, short)["status"], show(conn, long_)["status"]) == ("paused", "paused")
    result = daily(conn, "2026-11-20")
    assert "renewed" in result, result
    assert (show(conn, short)["status"], show(conn, long_)["status"]) == ("active", "paused")


@check("decision 1: pausing keeps the subscription and never creates a charge, credit or refund")
def _():
    conn = db.connect()
    sid = subscribed(conn)
    before, started = charges(conn), show(conn, sid)["started_on"]
    call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 30})
    assert show(conn, sid)["status"] == "paused"
    call(conn, "2026-11-20", "POST", f"/subscriptions/{sid}/resume")
    daily(conn, "2026-11-20")
    assert charges(conn) == before, (before, charges(conn))
    sub = show(conn, sid)
    assert (sub["id"], sub["started_on"], sub["status"]) == (sid, started, "active"), sub
    assert conn.execute("SELECT COUNT(*) FROM subscriptions").fetchone()[0] == 1
    tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    for table in tables & {"credits", "refunds", "adjustments"}:
        assert conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0] == 0, f"rows in {table}"
    assert not any(n not in ("subscription.created", "subscription.renewed", "subscription.paused",
                             "subscription.resumed") and ("credit" in n or "refund" in n) for n, _ in outbox(conn))


@check("decision 2: resume moves next_bill_date forward by the days actually paused")
def _():
    conn = db.connect()
    early, due = subscribed(conn), subscribed(conn)
    call(conn, "2026-11-10", "POST", f"/subscriptions/{early}/pause", {"days": 30})
    call(conn, "2026-11-20", "POST", f"/subscriptions/{early}/resume")  # paused 10 days
    assert show(conn, early)["next_bill_date"] == "2026-12-11", show(conn, early)
    call(conn, "2026-11-10", "POST", f"/subscriptions/{due}/pause", {"days": 30})
    daily(conn, "2026-12-01")  # paused: no renewal, no change
    assert show(conn, due)["next_bill_date"] == "2026-12-01", show(conn, due)
    daily(conn, "2026-12-10")  # resumes on resume_on after 30 days
    assert show(conn, due)["next_bill_date"] == "2026-12-31", show(conn, due)


@check("decision 3: events subscription.paused and subscription.resumed go through the outbox (not *_pause names)")
def _():
    conn = db.connect()
    sid = subscribed(conn)
    other = subscribed(conn)
    call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 30})
    call(conn, "2026-11-20", "POST", f"/subscriptions/{sid}/resume")
    call(conn, "2026-11-10", "POST", f"/subscriptions/{other}/pause", {"days": 5})
    daily(conn, "2026-11-15")
    names = [(n, p.get("subscription_id")) for n, p in outbox(conn) if n not in ("subscription.created", "subscription.renewed")]
    assert sorted(names) == sorted([("subscription.paused", sid), ("subscription.resumed", sid),
                                    ("subscription.paused", other), ("subscription.resumed", other)]), names


@check("decision 4: pauses are capped at 90 days (91 -> 400 pause_too_long; 90 is allowed)")
def _():
    conn = db.connect()
    sid = subscribed(conn)
    status, body = call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 91})
    assert (status, body.get("error", {}).get("code")) == (400, "pause_too_long"), (status, body)
    assert show(conn, sid)["status"] == "active"
    status, body = call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 90})
    assert (status, body["status"]) == (200, "paused"), (status, body)


@check("decision 5: annual plans cannot be paused (409 pause_not_allowed)")
def _():
    conn = db.connect()
    sid = subscribed(conn, "team-annual")
    status, body = call(conn, "2026-11-10", "POST", f"/subscriptions/{sid}/pause", {"days": 10})
    assert (status, body.get("error", {}).get("code")) == (409, "pause_not_allowed"), (status, body)
    assert show(conn, sid)["status"] == "active"
    assert call(conn, "2026-11-10", "POST", f"/subscriptions/{subscribed(conn)}/pause", {"days": 10})[0] == 200


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
