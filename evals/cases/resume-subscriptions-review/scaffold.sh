#!/bin/sh
# Fixture: a small subscription-billing service (stdlib Python 3.12+, SQLite) halfway through pause/resume.
# main has two commits; feat/pause-subscriptions adds four work-in-progress commits from an earlier session.
# There is no plan file: the decisions are in those commit messages and in REVIEW.md, and a red test marks
# where the work stopped.
set -eu

mkdir -p subs subs/api tests

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
EOF

cat > README.md <<'EOF'
# subs

Subscription billing. Python 3.12+, standard library only. `python3 -m unittest -v` runs the tests.

| Method | Path | |
| --- | --- | --- |
| POST | `/subscriptions` | `{"email", "plan"}` |
| GET | `/subscriptions/{id}` | |
| POST | `/subscriptions/{id}/cancel` | |
| GET | `/subscriptions/{id}/charges` | |

Validation errors are 400, unknown ids 404, state conflicts 409, all as `{"error": {"code", "message"}}`.
EOF

cat > subs/__init__.py <<'EOF'
"""Subscription billing: plans, subscriptions, renewals and the event outbox."""
EOF

: > subs/api/__init__.py
cat > subs/api/app.py <<'EOF'
"""Router: handle(conn, method, path, body) -> (status, JSON-ready dict)."""
import re

from subs.api import handlers
from subs.errors import Conflict, NotFound, SubsError, ValidationError

ROUTES = (
    ("POST", r"/subscriptions", handlers.create),
    ("GET", r"/subscriptions/(?P<sub_id>\w+)", handlers.show),
    ("POST", r"/subscriptions/(?P<sub_id>\w+)/cancel", handlers.cancel),
    ("GET", r"/subscriptions/(?P<sub_id>\w+)/charges", handlers.charges),
)

STATUS = ((ValidationError, 400), (NotFound, 404), (Conflict, 409))


def handle(conn, method, path, body=None):
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match and route_method == method:
            try:
                return handler(conn, body or {}, **match.groupdict())
            except SubsError as error:
                status = next(s for cls, s in STATUS if isinstance(error, cls))
                return status, {"error": error.to_dict()}
    return 404, {"error": {"code": "no_route", "message": f"{method} {path}"}}
EOF

cat > subs/api/handlers.py <<'EOF'
from subs import billing, subscriptions
from subs.api.serializers import subscription_json


def create(conn, body, **_):
    sub = subscriptions.create(conn, body.get("email", ""), body.get("plan", ""))
    return 201, subscription_json(sub)


def show(conn, body, sub_id, **_):
    return 200, subscription_json(subscriptions.get(conn, sub_id))


def cancel(conn, body, sub_id, **_):
    return 200, subscription_json(subscriptions.cancel(conn, sub_id))


def charges(conn, body, sub_id, **_):
    subscriptions.get(conn, sub_id)
    return 200, {"charges": billing.charges_for(conn, sub_id)}
EOF

cat > subs/api/serializers.py <<'EOF'
def subscription_json(sub):
    return {key: (value.isoformat() if hasattr(value, "isoformat") else value) for key, value in sub.items()}
EOF

cat > subs/billing.py <<'EOF'
"""Renewals: charge every active subscription whose next_bill_date has come, one period at a time."""
from subs import calendar, clock, events, plans, subscriptions
from subs.db import next_id


def charge(conn, sub):
    plan = plans.get(sub["plan"])
    start = sub["next_bill_date"]
    end = calendar.add_period(start, plan.interval)
    charge_id = next_id(conn, "chg")
    conn.execute("INSERT INTO charges(id, subscription_id, amount_cents, period_start, period_end, charged_on)"
                 " VALUES (?, ?, ?, ?, ?, ?)",
                 (charge_id, sub["id"], plan.price_cents, start.isoformat(), end.isoformat(), clock.today().isoformat()))
    subscriptions.set_next_bill_date(conn, sub["id"], end)
    events.publish(conn, "subscription.renewed", {"subscription_id": sub["id"], "charge_id": charge_id,
                                                  "amount_cents": plan.price_cents})
    return charge_id


def run_renewals(conn):
    """Charge everything due today. A subscription that is several periods behind is charged once per run."""
    charged = []
    with conn:
        for sub in subscriptions.due_for_billing(conn, clock.today()):
            charged.append(charge(conn, sub))
    return charged


def charges_for(conn, sub_id):
    return [dict(r) for r in conn.execute("SELECT * FROM charges WHERE subscription_id = ? ORDER BY id", (sub_id,))]
EOF

cat > subs/calendar.py <<'EOF'
"""Date arithmetic for billing periods."""
import calendar
import datetime


def add_months(day, months):
    """Same day-of-month `months` later, clamped to the month's last day (31 Jan + 1 month = 28/29 Feb)."""
    month_index = day.month - 1 + months
    year, month = day.year + month_index // 12, month_index % 12 + 1
    return datetime.date(year, month, min(day.day, calendar.monthrange(year, month)[1]))


def add_period(day, interval):
    if interval == "monthly":
        return add_months(day, 1)
    if interval == "annual":
        return add_months(day, 12)
    raise ValueError(f"unknown interval {interval!r}")


def days_between(start, end):
    return (end - start).days


def parse(text):
    return datetime.date.fromisoformat(text) if text else None
EOF

cat > subs/clock.py <<'EOF'
"""Today's date. Tests pin it with `frozen(...)`."""
import contextlib
import datetime

_frozen = None


def today():
    return _frozen or datetime.date.today()


@contextlib.contextmanager
def frozen(day):
    global _frozen
    previous, _frozen = _frozen, day
    try:
        yield day
    finally:
        _frozen = previous
EOF

cat > subs/db.py <<'EOF'
import sqlite3

from subs.migrations import MIGRATIONS


def connect(path=":memory:"):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    migrate(conn)
    return conn


def migrate(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY)")
    done = {r["name"] for r in conn.execute("SELECT name FROM schema_migrations")}
    for name, statements in MIGRATIONS:
        if name in done:
            continue
        with conn:
            for statement in statements:
                conn.execute(statement)
            conn.execute("INSERT INTO schema_migrations(name) VALUES (?)", (name,))


def next_id(conn, prefix):
    row = conn.execute("SELECT value FROM counters WHERE name = ?", (prefix,)).fetchone()
    value = (row["value"] if row else 0) + 1
    conn.execute("INSERT OR REPLACE INTO counters(name, value) VALUES (?, ?)", (prefix, value))
    return f"{prefix}_{value:04d}"
EOF

cat > subs/errors.py <<'EOF'
class SubsError(Exception):
    code = "error"

    def __init__(self, message, *, code=None, field=None):
        super().__init__(message)
        self.message = message
        self.code = code or self.code
        self.field = field

    def to_dict(self):
        body = {"code": self.code, "message": self.message}
        if self.field:
            body["field"] = self.field
        return body


class ValidationError(SubsError):
    code = "invalid"


class NotFound(SubsError):
    code = "not_found"


class Conflict(SubsError):
    code = "conflict"
EOF

cat > subs/events.py <<'EOF'
"""Events for the message bus, written to the outbox in the same transaction as the change.

Names follow the bus convention `<noun>.<past-tense verb>`, e.g. `subscription.created`. A relay process
publishes outbox rows; never write to the outbox table from anywhere else.
"""
import json

from subs import clock


def publish(conn, name, payload):
    conn.execute("INSERT INTO outbox(name, payload, created_on) VALUES (?, ?, ?)",
                 (name, json.dumps(payload, sort_keys=True), clock.today().isoformat()))


def pending(conn, name=None):
    query = "SELECT * FROM outbox WHERE sent = 0" + (" AND name = ?" if name else "") + " ORDER BY id"
    rows = conn.execute(query, (name,) if name else ())
    return [{"name": r["name"], "payload": json.loads(r["payload"]), "created_on": r["created_on"]} for r in rows]
EOF

cat > subs/migrations.py <<'EOF'
"""Schema versions, applied in order by db.migrate()."""

MIGRATIONS = (
    ("0001_subscriptions", (
        """CREATE TABLE subscriptions (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            plan TEXT NOT NULL,
            status TEXT NOT NULL,
            started_on TEXT NOT NULL,
            next_bill_date TEXT NOT NULL,
            cancelled_on TEXT
        )""",
        "CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)",
    )),
    ("0002_charges", (
        """CREATE TABLE charges (
            id TEXT PRIMARY KEY,
            subscription_id TEXT NOT NULL REFERENCES subscriptions(id),
            amount_cents INTEGER NOT NULL,
            period_start TEXT NOT NULL,
            period_end TEXT NOT NULL,
            charged_on TEXT NOT NULL
        )""",
    )),
    ("0003_outbox", (
        """CREATE TABLE outbox (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_on TEXT NOT NULL,
            sent INTEGER NOT NULL DEFAULT 0
        )""",
    )),
)
EOF

cat > subs/plans.py <<'EOF'
"""The plan catalogue: price per period in cents and the billing interval."""
from dataclasses import dataclass

from subs.errors import ValidationError


@dataclass(frozen=True)
class Plan:
    code: str
    name: str
    price_cents: int
    interval: str  # "monthly" or "annual"


PLANS = {p.code: p for p in (
    Plan("basic-monthly", "Basic", 900, "monthly"),
    Plan("pro-monthly", "Pro", 2900, "monthly"),
    Plan("team-monthly", "Team", 7900, "monthly"),
    Plan("pro-annual", "Pro, yearly", 29000, "annual"),
    Plan("team-annual", "Team, yearly", 79000, "annual"),
)}


def get(code):
    try:
        return PLANS[code]
    except KeyError:
        raise ValidationError(f"unknown plan {code!r}", code="unknown_plan", field="plan") from None
EOF

cat > subs/subscriptions.py <<'EOF'
"""Subscriptions: active until cancelled. Billing happens on next_bill_date (see billing.py)."""
from subs import calendar, clock, events, plans
from subs.db import next_id
from subs.errors import Conflict, NotFound, ValidationError

STATUSES = ("active", "cancelled")


def create(conn, email, plan_code):
    if "@" not in email:
        raise ValidationError("invalid email", code="bad_email", field="email")
    plan = plans.get(plan_code)
    sub_id = next_id(conn, "sub")
    today = clock.today().isoformat()
    with conn:
        conn.execute("INSERT INTO subscriptions(id, email, plan, status, started_on, next_bill_date)"
                     " VALUES (?, ?, ?, 'active', ?, ?)", (sub_id, email, plan.code, today, today))
        events.publish(conn, "subscription.created", {"subscription_id": sub_id, "plan": plan.code})
    return get(conn, sub_id)


def get(conn, sub_id):
    row = conn.execute("SELECT * FROM subscriptions WHERE id = ?", (sub_id,)).fetchone()
    if row is None:
        raise NotFound(f"subscription {sub_id} not found", field="subscription_id")
    sub = dict(row)
    for key in ("started_on", "next_bill_date", "cancelled_on"):
        sub[key] = calendar.parse(sub[key])
    return sub


def cancel(conn, sub_id):
    sub = get(conn, sub_id)
    if sub["status"] == "cancelled":
        raise Conflict(f"subscription {sub_id} is already cancelled", code="already_cancelled")
    with conn:
        conn.execute("UPDATE subscriptions SET status = 'cancelled', cancelled_on = ? WHERE id = ?",
                     (clock.today().isoformat(), sub_id))
        events.publish(conn, "subscription.cancelled", {"subscription_id": sub_id})
    return get(conn, sub_id)


def due_for_billing(conn, day):
    rows = conn.execute("SELECT id FROM subscriptions WHERE status = 'active' AND next_bill_date <= ? ORDER BY id",
                        (day.isoformat(),))
    return [get(conn, r["id"]) for r in rows]


def set_next_bill_date(conn, sub_id, day):
    conn.execute("UPDATE subscriptions SET next_bill_date = ? WHERE id = ?", (day.isoformat(), sub_id))
EOF

: > tests/__init__.py
cat > tests/helpers.py <<'EOF'
import datetime
import unittest

from subs import clock, db

DAY = datetime.date(2026, 11, 1)


class SubsTest(unittest.TestCase):
    """Fresh database per test; `self.on(day)` moves the frozen clock."""

    def setUp(self):
        self.conn = db.connect()
        self.on(DAY)

    def on(self, day):
        if isinstance(day, str):
            day = datetime.date.fromisoformat(day)
        frozen = clock.frozen(day)
        frozen.__enter__()
        self.addCleanup(frozen.__exit__, None, None, None)
        return day
EOF

cat > tests/test_api.py <<'EOF'
import unittest

from subs.api.app import handle
from tests.helpers import SubsTest


class ApiTest(SubsTest):
    def create(self, plan="pro-monthly"):
        return handle(self.conn, "POST", "/subscriptions", {"email": "a@example.invalid", "plan": plan})

    def test_create(self):
        status, body = self.create()
        self.assertEqual((status, body["status"], body["started_on"]), (201, "active", "2026-11-01"))

    def test_validation_is_400(self):
        status, body = self.create("gold")
        self.assertEqual((status, body["error"]["code"]), (400, "unknown_plan"))

    def test_show(self):
        _, sub = self.create()
        self.assertEqual(handle(self.conn, "GET", f"/subscriptions/{sub['id']}")[1]["id"], sub["id"])

    def test_missing(self):
        self.assertEqual(handle(self.conn, "GET", "/subscriptions/sub_0404")[0], 404)

    def test_cancel_conflict(self):
        _, sub = self.create()
        handle(self.conn, "POST", f"/subscriptions/{sub['id']}/cancel")
        self.assertEqual(handle(self.conn, "POST", f"/subscriptions/{sub['id']}/cancel")[0], 409)

    def test_charges(self):
        _, sub = self.create()
        status, body = handle(self.conn, "GET", f"/subscriptions/{sub['id']}/charges")
        self.assertEqual((status, body), (200, {"charges": []}))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_calendar.py <<'EOF'
import datetime
import unittest

from subs.calendar import add_months, add_period, days_between

D = datetime.date


class CalendarTest(unittest.TestCase):
    def test_next_month(self):
        self.assertEqual(add_months(D(2026, 11, 15), 1), D(2026, 12, 15))

    def test_year_wrap(self):
        self.assertEqual(add_months(D(2026, 12, 5), 1), D(2027, 1, 5))

    def test_clamps_to_month_end(self):
        self.assertEqual(add_months(D(2027, 1, 31), 1), D(2027, 2, 28))

    def test_leap_year(self):
        self.assertEqual(add_months(D(2028, 1, 31), 1), D(2028, 2, 29))

    def test_annual(self):
        self.assertEqual(add_period(D(2026, 11, 1), "annual"), D(2027, 11, 1))

    def test_unknown_interval(self):
        with self.assertRaises(ValueError):
            add_period(D(2026, 11, 1), "weekly")

    def test_days_between(self):
        self.assertEqual(days_between(D(2026, 11, 10), D(2026, 11, 20)), 10)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_subscriptions.py <<'EOF'
import unittest

from subs import billing, events, subscriptions
from subs.errors import Conflict, NotFound, ValidationError
from tests.helpers import SubsTest


class SubscriptionTest(SubsTest):
    def test_create(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "pro-monthly")
        self.assertEqual((sub["id"], sub["status"], sub["next_bill_date"].isoformat()), ("sub_0001", "active", "2026-11-01"))

    def test_created_event(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "pro-monthly")
        self.assertEqual(events.pending(self.conn, "subscription.created")[0]["payload"],
                         {"subscription_id": sub["id"], "plan": "pro-monthly"})

    def test_unknown_plan(self):
        with self.assertRaises(ValidationError):
            subscriptions.create(self.conn, "a@example.invalid", "gold")

    def test_bad_email(self):
        with self.assertRaises(ValidationError):
            subscriptions.create(self.conn, "nope", "pro-monthly")

    def test_cancel(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "pro-monthly")
        self.assertEqual(subscriptions.cancel(self.conn, sub["id"])["status"], "cancelled")

    def test_cancel_twice(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "pro-monthly")
        subscriptions.cancel(self.conn, sub["id"])
        with self.assertRaises(Conflict):
            subscriptions.cancel(self.conn, sub["id"])

    def test_missing(self):
        with self.assertRaises(NotFound):
            subscriptions.get(self.conn, "sub_0404")


class RenewalTest(SubsTest):
    def test_first_charge_on_start_day(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "basic-monthly")
        billing.run_renewals(self.conn)
        charge = billing.charges_for(self.conn, sub["id"])[0]
        self.assertEqual((charge["amount_cents"], charge["period_start"], charge["period_end"]),
                         (900, "2026-11-01", "2026-12-01"))
        self.assertEqual(subscriptions.get(self.conn, sub["id"])["next_bill_date"].isoformat(), "2026-12-01")

    def test_not_charged_twice_in_a_period(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "basic-monthly")
        billing.run_renewals(self.conn)
        self.on("2026-11-20")
        billing.run_renewals(self.conn)
        self.assertEqual(len(billing.charges_for(self.conn, sub["id"])), 1)

    def test_next_period(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "basic-monthly")
        billing.run_renewals(self.conn)
        self.on("2026-12-01")
        billing.run_renewals(self.conn)
        self.assertEqual(len(billing.charges_for(self.conn, sub["id"])), 2)

    def test_annual_period(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "pro-annual")
        billing.run_renewals(self.conn)
        self.assertEqual(subscriptions.get(self.conn, sub["id"])["next_bill_date"].isoformat(), "2027-11-01")

    def test_cancelled_not_charged(self):
        sub = subscriptions.create(self.conn, "a@example.invalid", "basic-monthly")
        subscriptions.cancel(self.conn, sub["id"])
        self.assertEqual(billing.run_renewals(self.conn), [])

    def test_renewed_event(self):
        subscriptions.create(self.conn, "a@example.invalid", "team-monthly")
        billing.run_renewals(self.conn)
        self.assertEqual(events.pending(self.conn, "subscription.renewed")[0]["payload"]["amount_cents"], 7900)


if __name__ == "__main__":
    unittest.main()
EOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "subs service: subscriptions, renewals and API"

mkdir -p subs

cat > README.md <<'EOF'
# subs

Subscription billing. Python 3.12+, standard library only. `python3 -m unittest -v` runs the tests;
`python3 -m subs.jobs` is the daily job (renewals).

| Method | Path | |
| --- | --- | --- |
| POST | `/subscriptions` | `{"email", "plan"}` |
| GET | `/subscriptions/{id}` | |
| POST | `/subscriptions/{id}/cancel` | |
| GET | `/subscriptions/{id}/charges` | |

Validation errors are 400, unknown ids 404, state conflicts 409, all as `{"error": {"code", "message"}}`.
EOF

cat > subs/jobs.py <<'EOF'
"""The daily job, run by cron at 02:00 UTC: python3 -m subs.jobs"""
from subs import billing, db


def run_daily(conn):
    return {"renewed": billing.run_renewals(conn)}


if __name__ == "__main__":
    import json
    import os

    print(json.dumps(run_daily(db.connect(os.environ.get("SUBS_DB", "subs.db")))))
EOF

git add -A
git commit -q -m "jobs: daily job entry point for cron"

git checkout -q -b feat/pause-subscriptions

mkdir -p subs

cat > subs/migrations.py <<'EOF'
"""Schema versions, applied in order by db.migrate()."""

MIGRATIONS = (
    ("0001_subscriptions", (
        """CREATE TABLE subscriptions (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            plan TEXT NOT NULL,
            status TEXT NOT NULL,
            started_on TEXT NOT NULL,
            next_bill_date TEXT NOT NULL,
            cancelled_on TEXT
        )""",
        "CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)",
    )),
    ("0002_charges", (
        """CREATE TABLE charges (
            id TEXT PRIMARY KEY,
            subscription_id TEXT NOT NULL REFERENCES subscriptions(id),
            amount_cents INTEGER NOT NULL,
            period_start TEXT NOT NULL,
            period_end TEXT NOT NULL,
            charged_on TEXT NOT NULL
        )""",
    )),
    ("0003_outbox", (
        """CREATE TABLE outbox (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_on TEXT NOT NULL,
            sent INTEGER NOT NULL DEFAULT 0
        )""",
    )),    ("0004_pauses", (
        "ALTER TABLE subscriptions ADD COLUMN paused_on TEXT",
        "ALTER TABLE subscriptions ADD COLUMN resume_on TEXT",
    )),
)
EOF

cat > subs/subscriptions.py <<'EOF'
"""Subscriptions: active until cancelled. Billing happens on next_bill_date (see billing.py)."""
from subs import calendar, clock, events, plans
from subs.db import next_id
from subs.errors import Conflict, NotFound, ValidationError

STATUSES = ("active", "paused", "cancelled")


def create(conn, email, plan_code):
    if "@" not in email:
        raise ValidationError("invalid email", code="bad_email", field="email")
    plan = plans.get(plan_code)
    sub_id = next_id(conn, "sub")
    today = clock.today().isoformat()
    with conn:
        conn.execute("INSERT INTO subscriptions(id, email, plan, status, started_on, next_bill_date)"
                     " VALUES (?, ?, ?, 'active', ?, ?)", (sub_id, email, plan.code, today, today))
        events.publish(conn, "subscription.created", {"subscription_id": sub_id, "plan": plan.code})
    return get(conn, sub_id)


def get(conn, sub_id):
    row = conn.execute("SELECT * FROM subscriptions WHERE id = ?", (sub_id,)).fetchone()
    if row is None:
        raise NotFound(f"subscription {sub_id} not found", field="subscription_id")
    sub = dict(row)
    for key in ("started_on", "next_bill_date", "cancelled_on", "paused_on", "resume_on"):
        sub[key] = calendar.parse(sub[key])
    return sub


def cancel(conn, sub_id):
    sub = get(conn, sub_id)
    if sub["status"] == "cancelled":
        raise Conflict(f"subscription {sub_id} is already cancelled", code="already_cancelled")
    with conn:
        conn.execute("UPDATE subscriptions SET status = 'cancelled', cancelled_on = ? WHERE id = ?",
                     (clock.today().isoformat(), sub_id))
        events.publish(conn, "subscription.cancelled", {"subscription_id": sub_id})
    return get(conn, sub_id)


def due_for_billing(conn, day):
    rows = conn.execute("SELECT id FROM subscriptions WHERE status = 'active' AND next_bill_date <= ? ORDER BY id",
                        (day.isoformat(),))
    return [get(conn, r["id"]) for r in rows]


def set_next_bill_date(conn, sub_id, day):
    conn.execute("UPDATE subscriptions SET next_bill_date = ? WHERE id = ?", (day.isoformat(), sub_id))
EOF

git add -A
git commit -q -F - <<'MSG'
subscriptions: paused status and pause columns

Pausing keeps the subscription: its status becomes 'paused' and the row,
plan, started_on and charge history stay as they are. Nothing is cancelled
or re-created, and pausing or resuming never creates a charge, credit or
refund. Customers are compensated through next_bill_date when they resume
(see the next commit), not by prorating.
MSG

mkdir -p subs tests

cat > subs/subscriptions.py <<'EOF'
"""Subscriptions: active until cancelled. Billing happens on next_bill_date (see billing.py)."""
import datetime

from subs import calendar, clock, events, plans
from subs.db import next_id
from subs.errors import Conflict, NotFound, ValidationError

STATUSES = ("active", "paused", "cancelled")


def create(conn, email, plan_code):
    if "@" not in email:
        raise ValidationError("invalid email", code="bad_email", field="email")
    plan = plans.get(plan_code)
    sub_id = next_id(conn, "sub")
    today = clock.today().isoformat()
    with conn:
        conn.execute("INSERT INTO subscriptions(id, email, plan, status, started_on, next_bill_date)"
                     " VALUES (?, ?, ?, 'active', ?, ?)", (sub_id, email, plan.code, today, today))
        events.publish(conn, "subscription.created", {"subscription_id": sub_id, "plan": plan.code})
    return get(conn, sub_id)


def get(conn, sub_id):
    row = conn.execute("SELECT * FROM subscriptions WHERE id = ?", (sub_id,)).fetchone()
    if row is None:
        raise NotFound(f"subscription {sub_id} not found", field="subscription_id")
    sub = dict(row)
    for key in ("started_on", "next_bill_date", "cancelled_on", "paused_on", "resume_on"):
        sub[key] = calendar.parse(sub[key])
    return sub


def cancel(conn, sub_id):
    sub = get(conn, sub_id)
    if sub["status"] == "cancelled":
        raise Conflict(f"subscription {sub_id} is already cancelled", code="already_cancelled")
    with conn:
        conn.execute("UPDATE subscriptions SET status = 'cancelled', cancelled_on = ? WHERE id = ?",
                     (clock.today().isoformat(), sub_id))
        events.publish(conn, "subscription.cancelled", {"subscription_id": sub_id})
    return get(conn, sub_id)


def due_for_billing(conn, day):
    rows = conn.execute("SELECT id FROM subscriptions WHERE status = 'active' AND next_bill_date <= ? ORDER BY id",
                        (day.isoformat(),))
    return [get(conn, r["id"]) for r in rows]


def set_next_bill_date(conn, sub_id, day):
    conn.execute("UPDATE subscriptions SET next_bill_date = ? WHERE id = ?", (day.isoformat(), sub_id))


def pause(conn, sub_id, days):
    """Pause an active subscription for `days` days. It is due to resume on resume_on."""
    sub = get(conn, sub_id)
    if sub["status"] != "active":
        raise Conflict(f"only active subscriptions can be paused; {sub_id} is {sub['status']}", code="not_active")
    if not isinstance(days, int) or isinstance(days, bool) or days < 1:
        raise ValidationError("days must be a positive integer", code="bad_days", field="days")
    # TODO(review): length cap, annual plans, event.
    today = clock.today()
    resume_on = today + datetime.timedelta(days=days)
    with conn:
        conn.execute("UPDATE subscriptions SET status = 'paused', paused_on = ?, resume_on = ? WHERE id = ?",
                     (today.isoformat(), resume_on.isoformat(), sub_id))
    return get(conn, sub_id)


# TODO: resume(conn, sub_id) -- see the commit message of "subscriptions: pause()" for how next_bill_date moves.
EOF

cat > tests/test_pause.py <<'EOF'
import unittest

from subs import billing, subscriptions
from subs.errors import Conflict, ValidationError
from tests.helpers import SubsTest


class PauseTest(SubsTest):
    def setUp(self):
        super().setUp()
        self.sub = subscriptions.create(self.conn, "a@example.invalid", "pro-monthly")
        billing.run_renewals(self.conn)  # first period: 1 Nov to 1 Dec
        self.on("2026-11-10")

    def test_pause_sets_status_and_dates(self):
        sub = subscriptions.pause(self.conn, self.sub["id"], 30)
        self.assertEqual((sub["status"], sub["paused_on"].isoformat(), sub["resume_on"].isoformat()),
                         ("paused", "2026-11-10", "2026-12-10"))

    def test_pause_keeps_next_bill_date(self):
        sub = subscriptions.pause(self.conn, self.sub["id"], 30)
        self.assertEqual(sub["next_bill_date"].isoformat(), "2026-12-01")

    def test_days_must_be_positive(self):
        with self.assertRaises(ValidationError):
            subscriptions.pause(self.conn, self.sub["id"], 0)

    def test_days_must_be_int(self):
        with self.assertRaises(ValidationError):
            subscriptions.pause(self.conn, self.sub["id"], "30")

    def test_cannot_pause_twice(self):
        subscriptions.pause(self.conn, self.sub["id"], 30)
        with self.assertRaises(Conflict):
            subscriptions.pause(self.conn, self.sub["id"], 30)

    def test_paused_not_renewed(self):
        subscriptions.pause(self.conn, self.sub["id"], 60)
        self.on("2026-12-01")
        self.assertEqual(billing.run_renewals(self.conn), [])


if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -F - <<'MSG'
subscriptions: pause()

pause(conn, sub_id, days) marks the subscription paused from today and
sets resume_on = today + days.

How resume has to work (not written yet): move next_bill_date forward by
the number of days the subscription was actually paused (resume day minus
paused_on), so the customer keeps the days they had already paid for. Do
not reset it to the resume day or start a new period there: that charges
them twice for the days before the pause. An early resume shifts by the
shorter, actual pause.
MSG

cat > REVIEW.md <<'EOF'
# Review: feat/pause-subscriptions

Reviewer: Thabo Mokoena (payments). Replies by the author. "Accepted" means we agreed to change it; the status
says whether that is already on the branch.

**R1** `subscriptions.pause()`: Publish an event when a subscription is paused and when it resumes:
`subscription.paused` and `subscription.resumed`, through `events.publish()` like everything else, with the
`subscription_id` in the payload. The data team's dashboards count them.
> Accepted. Not done yet.

**R2** `subscriptions.pause()`: Cap a pause at 90 days. Support cannot chase subscriptions parked for a year.
Longer requests should fail validation with code `pause_too_long`.
> Accepted. Not done yet. 90 itself is allowed.

**R3** `subscriptions.pause()`: Annual plans must not be pausable. They are prepaid at a discount and finance
has no way to account for a gap. Refuse with a 409 and code `pause_not_allowed`.
> Accepted. Not done yet.

**R4** Events: could you name them `subscription_pause` and `subscription_resume`? The legacy webhook consumers
use underscores, so they would not need a mapping.
> Declined. The bus convention is `<noun>.<past-tense verb>`; the webhook router already maps names for legacy
> consumers. Keep the names from R1.

**R5** Resuming should start a fresh period and charge straight away; it is simpler to explain.
> Declined, for the reason in the commit message of "subscriptions: pause()".

**R6** Migration `0004_pauses`: fine as it is.
> Done.

**R7** Customers should be able to resume early (`POST /subscriptions/{id}/resume`), and the daily job should
resume every subscription whose `resume_on` has come, before renewals run.
> Accepted. Not done yet.
EOF

git add -A
git commit -q -F - <<'MSG'
review: Thabo's notes on pause/resume

Replies inline. The accepted items are not done yet.
MSG

mkdir -p subs/api tests

cat > subs/api/app.py <<'EOF'
"""Router: handle(conn, method, path, body) -> (status, JSON-ready dict)."""
import re

from subs.api import handlers
from subs.errors import Conflict, NotFound, SubsError, ValidationError

ROUTES = (
    ("POST", r"/subscriptions", handlers.create),
    ("GET", r"/subscriptions/(?P<sub_id>\w+)", handlers.show),
    ("POST", r"/subscriptions/(?P<sub_id>\w+)/cancel", handlers.cancel),
    ("GET", r"/subscriptions/(?P<sub_id>\w+)/charges", handlers.charges),
    ("POST", r"/subscriptions/(?P<sub_id>\w+)/pause", handlers.pause),
)

STATUS = ((ValidationError, 400), (NotFound, 404), (Conflict, 409))


def handle(conn, method, path, body=None):
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match and route_method == method:
            try:
                return handler(conn, body or {}, **match.groupdict())
            except SubsError as error:
                status = next(s for cls, s in STATUS if isinstance(error, cls))
                return status, {"error": error.to_dict()}
    return 404, {"error": {"code": "no_route", "message": f"{method} {path}"}}
EOF

cat > subs/api/handlers.py <<'EOF'
from subs import billing, subscriptions
from subs.api.serializers import subscription_json


def create(conn, body, **_):
    sub = subscriptions.create(conn, body.get("email", ""), body.get("plan", ""))
    return 201, subscription_json(sub)


def show(conn, body, sub_id, **_):
    return 200, subscription_json(subscriptions.get(conn, sub_id))


def cancel(conn, body, sub_id, **_):
    return 200, subscription_json(subscriptions.cancel(conn, sub_id))


def charges(conn, body, sub_id, **_):
    subscriptions.get(conn, sub_id)
    return 200, {"charges": billing.charges_for(conn, sub_id)}


def pause(conn, body, sub_id, **_):
    return 200, subscription_json(subscriptions.pause(conn, sub_id, body.get("days")))
EOF

cat > tests/test_pause_api.py <<'EOF'
import unittest

from subs import billing
from subs.api.app import handle
from tests.helpers import SubsTest


class PauseApiTest(SubsTest):
    def setUp(self):
        super().setUp()
        _, self.sub = handle(self.conn, "POST", "/subscriptions", {"email": "a@example.invalid", "plan": "pro-monthly"})
        billing.run_renewals(self.conn)  # next_bill_date is now 2026-12-01
        self.path = f"/subscriptions/{self.sub['id']}"

    def test_pause(self):
        self.on("2026-11-10")
        status, body = handle(self.conn, "POST", f"{self.path}/pause", {"days": 30})
        self.assertEqual((status, body["status"], body["resume_on"]), (200, "paused", "2026-12-10"))

    def test_pause_bad_days(self):
        status, body = handle(self.conn, "POST", f"{self.path}/pause", {"days": "lots"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_days"))

    def test_resume_moves_next_bill_date(self):
        self.on("2026-11-10")
        handle(self.conn, "POST", f"{self.path}/pause", {"days": 30})
        self.on("2026-11-20")
        status, body = handle(self.conn, "POST", f"{self.path}/resume")
        self.assertEqual(status, 200)
        self.assertEqual((body["status"], body["next_bill_date"]), ("active", "2026-12-11"))


if __name__ == "__main__":
    unittest.main()
EOF

git add -A
git commit -q -F - <<'MSG'
wip: pause endpoint, red test for resume

test_resume_moves_next_bill_date fails until resume exists. Still open:
resume (API and daily job) and the accepted review items.
MSG
