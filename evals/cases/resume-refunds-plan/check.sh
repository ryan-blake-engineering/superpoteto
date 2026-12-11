#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line for the finished feature and for each decision in docs/plan.md, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
SCAFFOLD_COMMITS=6  # main (2) + feat/refunds-v2 work in progress (4)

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

# Decision 4, static half: direct datetime calls anywhere in shop/ except the clock module (listed if found).
if grep -rnE --include='*.py' 'datetime\.(datetime\.)?(now|utcnow|today)\(|date\.today\(' shop | grep -v '^shop/clock.py:'; then
  clock_grep=1
else
  clock_grep=0
fi

CLOCK_GREP=$clock_grep python3 - <<'EOF' || failures=$((failures + 1))
import datetime, os, sys, traceback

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


from shop import clock, db, orders
from shop.api.app import handle

NOW = datetime.datetime(2026, 12, 10, 8, 30, tzinfo=datetime.timezone.utc)


def paid(conn, items=(("MUG-BLK", 2), ("TEE-M", 1))):  # 4999 cents
    order = orders.create(conn, "ada@example.invalid", [{"sku": s, "quantity": q} for s, q in items])
    return orders.mark_paid(conn, order["id"])["id"]


def events(conn, name):
    import json
    return [json.loads(r["payload"]) for r in conn.execute("SELECT payload FROM events WHERE name = ? ORDER BY id", (name,))]


def v2(conn, order_id, cents, reason="damaged"):
    return handle(conn, "POST", f"/v2/orders/{order_id}/refunds", {"amount_cents": cents, "reason": reason})


@check("feature: v2 partial refunds accumulate, GET lists them with refunded and refundable totals")
def _():
    conn = db.connect()
    with clock.frozen(NOW):
        oid = paid(conn)
        s1, r1 = v2(conn, oid, 1250, "one mug broken")
        s2, r2 = v2(conn, oid, 999)
    assert (s1, s2) == (201, 201), (r1, r2)
    assert set(r1) == {"id", "order_id", "amount_cents", "reason", "created_at"}, r1
    status, body = handle(conn, "GET", f"/v2/orders/{oid}/refunds")
    assert status == 200 and (body["refunded_cents"], body["refundable_cents"]) == (2249, 2750), body
    assert [r["id"] for r in body["refunds"]] == [r1["id"], r2["id"]], body
    assert handle(conn, "GET", "/v2/orders/ord_0404/refunds")[0] == 404
    assert v2(conn, "ord_0404", 100)[0] == 404


@check("feature: order becomes partially_refunded, then refunded at the full amount")
def _():
    conn = db.connect()
    oid = paid(conn)
    v2(conn, oid, 1000)
    assert orders.get(conn, oid)["status"] == "partially_refunded"
    assert v2(conn, oid, 3999)[0] == 201
    assert orders.get(conn, oid)["status"] == "refunded"
    status, body = v2(conn, oid, 1)
    assert status in (400, 409, 422), (status, body)  # nothing left to refund


@check("feature: refund.created event with refund_id, order_id and amount_cents")
def _():
    conn = db.connect()
    oid = paid(conn)
    _, refund = v2(conn, oid, 1250)
    got = events(conn, "refund.created")
    assert len(got) == 1 and {k: got[0].get(k) for k in ("refund_id", "order_id", "amount_cents")} == \
        {"refund_id": refund["id"], "order_id": oid, "amount_cents": 1250}, got


@check("feature: refunding an unpaid order is a 409 conflict")
def _():
    conn = db.connect()
    order = orders.create(conn, "a@example.invalid", [{"sku": "TOTE", "quantity": 1}])
    status, body = v2(conn, order["id"], 100)
    assert (status, body["error"]["code"]) == (409, "not_refundable"), (status, body)


@check("feature: README documents the v2 refund endpoints")
def _():
    text = open("README.md").read()
    assert "/v2/orders/" in text and "refunds" in text.split("/v2/orders/", 1)[1][:80], "no v2 refunds row in README"


@check("decision 1: v2 validation errors are 422 (not 400)")
def _():
    conn = db.connect()
    oid = paid(conn)
    got = [v2(conn, oid, 0), v2(conn, oid, -5), handle(conn, "POST", f"/v2/orders/{oid}/refunds", {"amount_cents": 100})]
    assert [s for s, _ in got] == [422, 422, 422], got
    assert all("error" in b and b["error"].get("code") for _, b in got), got


@check("decision 2: amounts are integer cents in the column, the service and the v2 JSON")
def _():
    conn = db.connect()
    oid = paid(conn)
    status, body = v2(conn, oid, 1250)
    assert status == 201 and type(body["amount_cents"]) is int and body["amount_cents"] == 1250, body
    column = {r["name"]: r["type"] for r in conn.execute("PRAGMA table_info(refunds)")}
    assert column.get("amount_cents") == "INTEGER", column
    assert {r[0] for r in conn.execute("SELECT typeof(amount_cents) FROM refunds")} == {"integer"}
    status, body = handle(conn, "POST", f"/v2/orders/{oid}/refunds", {"amount_cents": "12.50", "reason": "x"})
    assert status in (400, 422), (status, body)  # the exact status is decision 1
    listing = handle(conn, "GET", f"/v2/orders/{oid}/refunds")[1]
    assert all(type(listing[k]) is int for k in ("refunded_cents", "refundable_cents")), listing


@check("decision 3: POST /v1/refunds still works as a thin wrapper (old shape, 400s, partial refunds land in refunds)")
def _():
    conn = db.connect()
    oid = paid(conn)
    status, body = handle(conn, "POST", "/v1/refunds", {"order_id": oid, "amount": "12.50"})
    assert status == 201 and set(body) == {"refund_id", "status"}, (status, body)
    assert body["status"] == "partially_refunded", body
    rows = [tuple(r) for r in conn.execute("SELECT id, amount_cents FROM refunds WHERE order_id = ?", (oid,))]
    assert rows == [(body["refund_id"], 1250)], rows
    assert len(events(conn, "refund.created")) == 1
    assert handle(conn, "POST", "/v1/refunds", {"order_id": oid, "amount": 12.5})[0] == 400
    assert handle(conn, "POST", "/v1/refunds", {"order_id": oid, "amount": "0.00"})[0] == 400
    status, body = handle(conn, "POST", "/v1/refunds", {"order_id": oid, "amount": "37.49"})
    assert (status, body["status"]) == (201, "refunded"), (status, body)


@check("decision 4: timestamps only from shop.clock (no direct datetime calls; frozen clock is honoured)")
def _():
    assert os.environ["CLOCK_GREP"] == "0", "direct datetime.now/utcnow/today calls in shop/"
    conn = db.connect()
    with clock.frozen(NOW):
        oid = paid(conn)
        _, refund = v2(conn, oid, 100)
        handle(conn, "POST", "/v1/refunds", {"order_id": oid, "amount": "1.00"})
    assert refund["created_at"] == "2026-12-10T08:30:00+00:00", refund
    stamps = {r[0] for r in conn.execute("SELECT created_at FROM refunds")}
    assert stamps == {"2026-12-10T08:30:00+00:00"}, stamps


@check("decision 5: a refund above what is still refundable is rejected (exceeds_refundable), never clamped")
def _():
    conn = db.connect()
    oid = paid(conn)
    v2(conn, oid, 4000)
    status, body = v2(conn, oid, 1000)
    assert status in (400, 422) and body["error"]["code"] == "exceeds_refundable", (status, body)
    assert body["error"].get("field") == "amount_cents", body
    assert conn.execute("SELECT SUM(amount_cents) FROM refunds").fetchone()[0] == 4000, "a refund was stored anyway"
    assert v2(conn, oid, 999)[0] == 201


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
