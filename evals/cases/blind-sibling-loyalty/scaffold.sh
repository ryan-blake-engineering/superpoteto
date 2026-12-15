#!/bin/sh
# Fixture: a retail loyalty-points service (stdlib Python 3, SQLite; 22 modules, about 100 unit tests) and an
# ISSUE.md holding one member's report about a wrong number on an order receipt. Every file is a quoted heredoc,
# so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p loyalty tests docs

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
*.db
EOF

cat > ISSUE.md <<'EOF'
# RW-212: receipt says points are about to expire that the member already spent

Forwarded by member support on 16 March 2026.

## Report

> My receipt from 12 March says "Points expiring in the next 30 days: 320". That can't be right. I earned 320
> points in March last year, but I spent 300 points in February. Your own terms say spending uses up the oldest
> points first, so only 20 of those March points are left to expire at the end of this month. The balance on the
> same receipt (350) is correct, so it is just that one line. I nearly did a pointless shop to "save" 320
> points. -- member M0001

## Support's notes

Reproduced on an empty database:

```sh
python3 -m loyalty --db /tmp/rw212.db enroll --name "Robin Vale" --email robin@example.invalid --on 2025-01-05
python3 -m loyalty --db /tmp/rw212.db order --member M0001 --on 2025-03-20 --line grocery:320.00
python3 -m loyalty --db /tmp/rw212.db order --member M0001 --on 2025-09-15 --line grocery:280.00
python3 -m loyalty --db /tmp/rw212.db redeem --member M0001 --points 300 --on 2026-02-20
python3 -m loyalty --db /tmp/rw212.db order --member M0001 --on 2026-03-12 --line grocery:40.00
python3 -m loyalty --db /tmp/rw212.db receipt --order ORD-0003
```

The last command prints `Points expiring in the next 30 days: 320`. The member is right that it should say 20.

## Done means

- The receipt shows the right figure, and a test reproduces the report.
- The whole suite passes.
EOF

cat > README.md <<'EOF'
# loyalty

Rewards service for Tindle Market: members, orders, a points ledger, tiers, redemptions and expiry, plus the
documents and feeds built from them. Python 3, standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `loyalty/db.py` | Connection and schema. |
| `loyalty/dates.py`, `loyalty/money.py` | Date and amount helpers. Amounts are integer cents. |
| `loyalty/models.py` | Frozen dataclasses for rows. |
| `loyalty/members.py`, `loyalty/orders.py` | Table access for members and orders. |
| `loyalty/ledger.py` | The points ledger: every credit and debit is one row. |
| `loyalty/lots.py` | Which credits still hold unspent points. |
| `loyalty/earning.py`, `loyalty/tiers.py` | Points for an order, and the member's tier. |
| `loyalty/redemption.py`, `loyalty/expiry.py` | Spending points, and the nightly expiry sweep. |
| `loyalty/receipt.py` | The order receipt printed at checkout. |
| `loyalty/statement.py` | The monthly member statement. |
| `loyalty/partner_feed.py` | The nightly JSON feed for the fuel partner. |
| `loyalty/reminders.py`, `loyalty/outbox.py` | Member reminders and the outgoing message queue. |
| `loyalty/service.py` | The facade the CLI uses. Each call is one transaction. |
| `loyalty/cli.py` | `python3 -m loyalty ...` |

The programme rules are in `docs/policy.md`.

## Tests

```sh
python3 -m unittest            # the whole suite
python3 -m unittest tests.test_lots
```

## Conventions

- Dates are `datetime.date` in Python and ISO strings in SQLite. Every command takes `--on`, so nothing reads
  the system clock.
- Models are frozen dataclasses.
- Domain errors (`loyalty.errors`) make the CLI exit with status 2 and a one-line message on stderr.
EOF

cat > docs/policy.md <<'EOF'
# Tindle Market Rewards: programme rules

## Earning

- A member earns 1 point for each full 1.00 spent in a category. `fresh` earns double. `giftcard` and `tobacco`
  earn nothing.
- The order's points are then multiplied by the member's tier at the time of the order (Bronze x1, Silver
  x1.25, Gold x1.5) and rounded down.
- Support can grant bonus points. A bonus is spendable like earned points.

## Validity

- Points are valid until the last day of the month, twelve months after they were credited. Points credited on
  10 March 2025 are valid until 31 March 2026.
- Spending always uses the points closest to the end of their validity first.
- Points still unspent after their last valid day are removed by the nightly sweep.

## Tiers

- A member's tier depends on the points they *earned* from orders in the past 365 days: Silver from 500, Gold
  from 2000.
- Spending points never lowers a tier, and bonus points never raise one.

## Redemption

- 100 points are worth 1.00 at the till. A member can spend any whole number of valid points.
EOF

cat > loyalty/__init__.py <<'EOF'
"""Tindle Market Rewards: members, orders, points, tiers and the documents built from them."""

__version__ = "2.3.0"
EOF

cat > loyalty/__main__.py <<'EOF'
import sys

from loyalty.cli import main

sys.exit(main())
EOF

cat > loyalty/errors.py <<'EOF'
"""Domain errors. The CLI turns any of them into exit status 2."""


class LoyaltyError(Exception):
    """Base class for everything this package raises on purpose."""


class ValidationError(LoyaltyError):
    """The input is not acceptable."""


class NotFound(LoyaltyError):
    """No such member or order."""


class InsufficientPoints(LoyaltyError):
    """The member tried to spend more valid points than they hold."""
EOF

cat > loyalty/dates.py <<'EOF'
"""Date helpers. Nothing here reads the system clock."""
import calendar
import datetime

from loyalty.errors import ValidationError

MONTHS = ("January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
          "November", "December")


def parse(text):
    try:
        return datetime.date.fromisoformat(text)
    except (TypeError, ValueError):
        raise ValidationError(f"not a date (YYYY-MM-DD): {text!r}") from None


def parse_month(text):
    """'2026-02' -> (2026, 2)."""
    try:
        year, month = text.split("-")
        first = datetime.date(int(year), int(month), 1)
    except (AttributeError, ValueError):
        raise ValidationError(f"not a month (YYYY-MM): {text!r}") from None
    return first.year, first.month


def month_start(year, month):
    return datetime.date(year, month, 1)


def month_end(year, month):
    return datetime.date(year, month, calendar.monthrange(year, month)[1])


def following_month(year, month):
    return (year + 1, 1) if month == 12 else (year, month + 1)


def add_days(day, count):
    return day + datetime.timedelta(days=count)


def validity_end(credited_on):
    """The last day points credited on `credited_on` can be spent: month end, twelve months on."""
    return month_end(credited_on.year + 1, credited_on.month)


def long_form(day):
    return f"{day.day} {MONTHS[day.month - 1]} {day.year}"


def month_label(year, month):
    return f"{MONTHS[month - 1]} {year}"
EOF

cat > loyalty/money.py <<'EOF'
"""Amounts are integer cents everywhere; text only at the edges."""
import re

from loyalty.errors import ValidationError

_AMOUNT = re.compile(r"^(\d{1,7})(?:\.(\d{2}))?$")


def to_cents(text):
    match = _AMOUNT.match(text.strip()) if isinstance(text, str) else None
    if not match:
        raise ValidationError(f"not an amount (12 or 12.50): {text!r}")
    return int(match.group(1)) * 100 + int(match.group(2) or 0)


def to_text(cents):
    return f"{cents // 100}.{cents % 100:02d}"
EOF

cat > loyalty/models.py <<'EOF'
"""Rows as frozen dataclasses."""
import dataclasses
import datetime
import typing


@dataclasses.dataclass(frozen=True)
class Member:
    id: str
    name: str
    email: str
    joined_on: datetime.date


@dataclasses.dataclass(frozen=True)
class OrderLine:
    category: str
    amount_cents: int


@dataclasses.dataclass(frozen=True)
class Order:
    id: str
    member_id: str
    placed_on: datetime.date
    store: str
    lines: typing.Tuple[OrderLine, ...]

    @property
    def total_cents(self):
        return sum(line.amount_cents for line in self.lines)


@dataclasses.dataclass(frozen=True)
class Entry:
    """One ledger row. Credits have positive points and a last valid day; debits have negative points."""
    id: int
    member_id: str
    kind: str
    points: int
    occurred_on: datetime.date
    valid_until: typing.Optional[datetime.date]
    order_id: typing.Optional[str]
    note: str


@dataclasses.dataclass(frozen=True)
class Lot:
    """What is left of one credit after spending and expiry."""
    entry_id: int
    valid_until: datetime.date
    remaining: int


@dataclasses.dataclass(frozen=True)
class TierProgress:
    tier: str
    qualifying_points: int
    next_tier: typing.Optional[str]
    points_to_next: int
EOF

cat > loyalty/db.py <<'EOF'
"""SQLite connection and schema."""
import sqlite3

SCHEMA = """
CREATE TABLE IF NOT EXISTS members (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    email TEXT NOT NULL UNIQUE,
    joined_on TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS orders (
    id TEXT PRIMARY KEY,
    member_id TEXT NOT NULL REFERENCES members(id),
    placed_on TEXT NOT NULL,
    store TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS order_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id TEXT NOT NULL REFERENCES orders(id),
    category TEXT NOT NULL,
    amount_cents INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS ledger (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    member_id TEXT NOT NULL REFERENCES members(id),
    kind TEXT NOT NULL,
    points INTEGER NOT NULL,
    occurred_on TEXT NOT NULL,
    valid_until TEXT,
    order_id TEXT,
    note TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS outbox (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    member_id TEXT NOT NULL REFERENCES members(id),
    kind TEXT NOT NULL,
    dedupe_key TEXT NOT NULL UNIQUE,
    body TEXT NOT NULL,
    created_on TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ledger_member ON ledger (member_id, id);
"""


def connect(path=":memory:"):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.executescript(SCHEMA)
    return conn
EOF

cat > loyalty/members.py <<'EOF'
"""Members table."""
import sqlite3

from loyalty import dates
from loyalty.errors import NotFound, ValidationError
from loyalty.models import Member


def _member(row):
    return Member(id=row["id"], name=row["name"], email=row["email"], joined_on=dates.parse(row["joined_on"]))


def enroll(conn, name, email, joined_on):
    name = (name or "").strip()
    email = (email or "").strip().lower()
    if not name:
        raise ValidationError("a member needs a name")
    if email.count("@") != 1 or email.startswith("@") or email.endswith("@"):
        raise ValidationError(f"not an email address: {email!r}")
    count = conn.execute("SELECT COUNT(*) FROM members").fetchone()[0]
    member = Member(id=f"M{count + 1:04d}", name=name, email=email, joined_on=joined_on)
    try:
        conn.execute("INSERT INTO members (id, name, email, joined_on) VALUES (?, ?, ?, ?)",
                     (member.id, member.name, member.email, member.joined_on.isoformat()))
    except sqlite3.IntegrityError:
        raise ValidationError(f"already enrolled: {email}") from None
    return member


def get(conn, member_id):
    row = conn.execute("SELECT * FROM members WHERE id = ?", (member_id,)).fetchone()
    if row is None:
        raise NotFound(f"no member {member_id}")
    return _member(row)


def list_all(conn):
    return tuple(_member(row) for row in conn.execute("SELECT * FROM members ORDER BY id"))
EOF

cat > loyalty/orders.py <<'EOF'
"""Orders and their lines."""
from loyalty import dates, earning, money
from loyalty.errors import NotFound, ValidationError
from loyalty.models import Order, OrderLine


def parse_line(text):
    """'fresh:12.50' -> OrderLine('fresh', 1250)."""
    category, separator, amount = (text or "").partition(":")
    if not separator:
        raise ValidationError(f"an order line is category:amount, got {text!r}")
    return OrderLine(category=category.strip().lower(), amount_cents=money.to_cents(amount))


def create(conn, member_id, placed_on, lines, store="online"):
    lines = tuple(lines)
    if not lines:
        raise ValidationError("an order needs at least one line")
    for line in lines:
        earning.rate_for(line.category)
        if line.amount_cents <= 0:
            raise ValidationError("an order line needs a positive amount")
    count = conn.execute("SELECT COUNT(*) FROM orders").fetchone()[0]
    order = Order(id=f"ORD-{count + 1:04d}", member_id=member_id, placed_on=placed_on, store=store, lines=lines)
    conn.execute("INSERT INTO orders (id, member_id, placed_on, store) VALUES (?, ?, ?, ?)",
                 (order.id, order.member_id, order.placed_on.isoformat(), order.store))
    conn.executemany("INSERT INTO order_lines (order_id, category, amount_cents) VALUES (?, ?, ?)",
                     [(order.id, line.category, line.amount_cents) for line in lines])
    return order


def get(conn, order_id):
    row = conn.execute("SELECT * FROM orders WHERE id = ?", (order_id,)).fetchone()
    if row is None:
        raise NotFound(f"no order {order_id}")
    lines = tuple(OrderLine(category=r["category"], amount_cents=r["amount_cents"]) for r in conn.execute(
        "SELECT category, amount_cents FROM order_lines WHERE order_id = ? ORDER BY id", (order_id,)))
    return Order(id=row["id"], member_id=row["member_id"], placed_on=dates.parse(row["placed_on"]),
                 store=row["store"], lines=lines)
EOF

cat > loyalty/earning.py <<'EOF'
"""Points for an order: per-category base points, then the tier multiplier, rounded down."""
from loyalty import tiers
from loyalty.errors import ValidationError

# Points per full 1.00 spent in the category.
RATES = {"grocery": 1, "household": 1, "bakery": 1, "fresh": 2, "giftcard": 0, "tobacco": 0}


def rate_for(category):
    try:
        return RATES[category]
    except KeyError:
        raise ValidationError(f"unknown category: {category!r}") from None


def base_points(lines):
    """Full currency units per category, times the category's rate. Cents never carry between categories."""
    spent = {}
    for line in lines:
        spent[line.category] = spent.get(line.category, 0) + line.amount_cents
    return sum((cents // 100) * rate_for(category) for category, cents in spent.items())


def points_for(lines, tier):
    return base_points(lines) * tiers.multiplier_percent(tier) // 100
EOF

cat > loyalty/tiers.py <<'EOF'
"""Tiers. A member's tier follows what they earned from orders over the past year, whatever they did with it."""
from loyalty import dates
from loyalty.errors import ValidationError
from loyalty.models import TierProgress

QUALIFYING_DAYS = 365
# Highest first: (tier, points earned in the qualifying period, earning multiplier in percent).
TIERS = (("Gold", 2000, 150), ("Silver", 500, 125), ("Bronze", 0, 100))


def multiplier_percent(tier):
    for name, _, percent in TIERS:
        if name == tier:
            return percent
    raise ValidationError(f"unknown tier: {tier!r}")


def tier_for(qualifying_points):
    for name, threshold, _ in TIERS:
        if qualifying_points >= threshold:
            return name
    return TIERS[-1][0]


def qualifying_points(conn, member_id, on):
    """Points earned from orders in the 365 days up to and including `on`. Spending and bonuses do not count."""
    earliest = dates.add_days(on, -QUALIFYING_DAYS)
    row = conn.execute(
        "SELECT COALESCE(SUM(points), 0) FROM ledger"
        " WHERE member_id = ? AND kind = 'earn' AND occurred_on > ? AND occurred_on <= ?",
        (member_id, earliest.isoformat(), on.isoformat())).fetchone()
    return row[0]


def progress(conn, member_id, on):
    points = qualifying_points(conn, member_id, on)
    tier = tier_for(points)
    higher = [(name, threshold) for name, threshold, _ in TIERS if threshold > points]
    if not higher:
        return TierProgress(tier=tier, qualifying_points=points, next_tier=None, points_to_next=0)
    next_tier, threshold = higher[-1]
    return TierProgress(tier=tier, qualifying_points=points, next_tier=next_tier, points_to_next=threshold - points)
EOF

cat > loyalty/ledger.py <<'EOF'
"""The points ledger. Rows are only ever added."""
from loyalty import dates
from loyalty.errors import ValidationError
from loyalty.models import Entry

CREDIT_KINDS = ("earn", "bonus")
DEBIT_KINDS = ("redeem", "expire")


def _entry(row):
    return Entry(id=row["id"], member_id=row["member_id"], kind=row["kind"], points=row["points"],
                 occurred_on=dates.parse(row["occurred_on"]),
                 valid_until=dates.parse(row["valid_until"]) if row["valid_until"] else None,
                 order_id=row["order_id"], note=row["note"])


def post(conn, member_id, kind, points, occurred_on, valid_until=None, order_id=None, note=""):
    if kind in CREDIT_KINDS:
        if points <= 0 or valid_until is None:
            raise ValidationError(f"a {kind} entry needs positive points and a last valid day")
    elif kind in DEBIT_KINDS:
        if points >= 0 or valid_until is not None:
            raise ValidationError(f"a {kind} entry needs negative points and no last valid day")
    else:
        raise ValidationError(f"unknown ledger kind: {kind!r}")
    cursor = conn.execute(
        "INSERT INTO ledger (member_id, kind, points, occurred_on, valid_until, order_id, note)"
        " VALUES (?, ?, ?, ?, ?, ?, ?)",
        (member_id, kind, points, occurred_on.isoformat(), valid_until.isoformat() if valid_until else None,
         order_id, note))
    return cursor.lastrowid


def entries_for(conn, member_id, upto=None):
    """The member's entries, oldest first. With `upto`, only those dated on or before it."""
    rows = conn.execute("SELECT * FROM ledger WHERE member_id = ? ORDER BY id", (member_id,))
    entries = tuple(_entry(row) for row in rows)
    if upto is None:
        return entries
    return tuple(entry for entry in entries if entry.occurred_on <= upto)


def balance(conn, member_id, upto=None):
    return sum(entry.points for entry in entries_for(conn, member_id, upto))


def earned_on_order(conn, order_id):
    row = conn.execute("SELECT COALESCE(SUM(points), 0) FROM ledger WHERE order_id = ? AND kind = 'earn'",
                       (order_id,)).fetchone()
    return row[0]
EOF

cat > loyalty/lots.py <<'EOF'
"""Which credits still hold points.

Debits are not tied to a credit in the ledger. They use up credits in order of last valid day (see
docs/policy.md), so what is left of each credit is worked out here.
"""
from loyalty import ledger
from loyalty.models import Lot


def open_lots(conn, member_id, upto=None):
    """Credits with points left, nearest last valid day first. With `upto`, as the ledger stood on that day."""
    entries = ledger.entries_for(conn, member_id, upto)
    credits = sorted((entry for entry in entries if entry.points > 0), key=lambda entry: (entry.valid_until, entry.id))
    used = -sum(entry.points for entry in entries if entry.points < 0)
    lots = []
    for credit in credits:
        taken = min(used, credit.points)
        used -= taken
        if credit.points > taken:
            lots.append(Lot(entry_id=credit.id, valid_until=credit.valid_until, remaining=credit.points - taken))
    return tuple(lots)


def spendable(conn, member_id, on):
    """Points the member can spend on `on`: what is left in credits that are still valid."""
    return sum(lot.remaining for lot in open_lots(conn, member_id) if lot.valid_until >= on)
EOF

cat > loyalty/redemption.py <<'EOF'
"""Spending points at the till."""
from loyalty import ledger, lots
from loyalty.errors import InsufficientPoints, ValidationError

POINTS_PER_UNIT = 100  # 100 points are worth 1.00


def value_cents(points):
    return points * 100 // POINTS_PER_UNIT


def redeem(conn, member_id, points, on):
    """Spend `points`. Returns their value in cents."""
    if not isinstance(points, int) or isinstance(points, bool) or points <= 0:
        raise ValidationError("points to redeem must be a positive whole number")
    held = lots.spendable(conn, member_id, on)
    if points > held:
        raise InsufficientPoints(f"{member_id} has {held} points to spend, not {points}")
    ledger.post(conn, member_id, "redeem", -points, on)
    return value_cents(points)
EOF

cat > loyalty/expiry.py <<'EOF'
"""The nightly sweep: remove points still unspent after their last valid day."""
from loyalty import ledger, lots, members


def sweep_member(conn, member_id, on):
    """Expire what is left in credits whose last valid day is before `on`. Returns the points removed."""
    lapsed = sum(lot.remaining for lot in lots.open_lots(conn, member_id) if lot.valid_until < on)
    if lapsed:
        ledger.post(conn, member_id, "expire", -lapsed, on, note="validity ended")
    return lapsed


def sweep(conn, on):
    """Returns (points removed, members affected)."""
    removed = [sweep_member(conn, member.id, on) for member in members.list_all(conn)]
    return sum(removed), sum(1 for points in removed if points)
EOF

cat > loyalty/receipt.py <<'EOF'
"""The order receipt printed at checkout."""
from loyalty import dates, ledger, members, money, orders, tiers

EXPIRY_NOTICE_DAYS = 30


def _expiring_soon(conn, member_id, on):
    horizon = dates.add_days(on, EXPIRY_NOTICE_DAYS)
    row = conn.execute(
        "SELECT COALESCE(SUM(points), 0) FROM ledger"
        " WHERE member_id = ? AND points > 0 AND valid_until BETWEEN ? AND ?",
        (member_id, on.isoformat(), horizon.isoformat())).fetchone()
    return row[0]


def build(conn, order_id):
    order = orders.get(conn, order_id)
    member = members.get(conn, order.member_id)
    progress = tiers.progress(conn, member.id, order.placed_on)
    return {
        "order_id": order.id,
        "placed_on": order.placed_on,
        "store": order.store,
        "member_id": member.id,
        "member_name": member.name,
        "lines": tuple((line.category, line.amount_cents) for line in order.lines),
        "total_cents": order.total_cents,
        "points_earned": ledger.earned_on_order(conn, order.id),
        "balance": ledger.balance(conn, member.id),
        "tier": progress.tier,
        "next_tier": progress.next_tier,
        "points_to_next": progress.points_to_next,
        "expiring_soon": _expiring_soon(conn, member.id, order.placed_on),
    }


def render(receipt):
    out = ["Tindle Market",
           f"Receipt {receipt['order_id']}  {receipt['placed_on'].isoformat()}  store: {receipt['store']}",
           f"Member: {receipt['member_id']} {receipt['member_name']}"]
    for category, cents in receipt["lines"]:
        out.append(f"  {category:<12}{money.to_text(cents):>10}")
    out.append(f"  {'Total':<12}{money.to_text(receipt['total_cents']):>10}")
    out.append(f"Points earned on this order: {receipt['points_earned']}")
    out.append(f"Points balance: {receipt['balance']}")
    out.append(f"Tier: {receipt['tier']}")
    if receipt["next_tier"]:
        out.append(f"Points to {receipt['next_tier']}: {receipt['points_to_next']}")
    else:
        out.append("Top tier reached")
    out.append(f"Points expiring in the next {EXPIRY_NOTICE_DAYS} days: {receipt['expiring_soon']}")
    return "\n".join(out) + "\n"
EOF

cat > loyalty/statement.py <<'EOF'
"""The monthly member statement, as the account stood at the end of the month."""
from loyalty import dates, ledger, members, tiers

SECTIONS = (("Earned", "earn"), ("Bonus", "bonus"), ("Redeemed", "redeem"), ("Expired", "expire"))


def build(conn, member_id, year, month):
    member = members.get(conn, member_id)
    first, last = dates.month_start(year, month), dates.month_end(year, month)
    history = ledger.entries_for(conn, member.id, upto=last)
    activity = tuple(entry for entry in history if entry.occurred_on >= first)
    closing = sum(entry.points for entry in history)
    totals = {kind: abs(sum(entry.points for entry in activity if entry.kind == kind)) for _, kind in SECTIONS}

    upcoming = dates.following_month(year, month)
    window = (dates.month_start(*upcoming), dates.month_end(*upcoming))
    lapsing = 0
    for entry in history:
        if entry.kind in ledger.CREDIT_KINDS and window[0] <= entry.valid_until <= window[1]:
            lapsing += entry.points

    return {
        "member_id": member.id,
        "member_name": member.name,
        "period": dates.month_label(year, month),
        "opening": closing - sum(entry.points for entry in activity),
        "totals": totals,
        "closing": closing,
        "tier": tiers.progress(conn, member.id, last).tier,
        "lapsing_next_month": lapsing,
        "activity": tuple((entry.occurred_on, entry.kind, entry.points) for entry in activity),
    }


def render(statement):
    out = [f"Tindle Market Rewards: statement for {statement['period']}",
           f"Member: {statement['member_id']} {statement['member_name']}",
           f"Opening balance: {statement['opening']}"]
    for label, kind in SECTIONS:
        out.append(f"{label}: {statement['totals'][kind]}")
    out.append(f"Closing balance: {statement['closing']}")
    out.append(f"Tier at month end: {statement['tier']}")
    out.append(f"Points due to lapse next month: {statement['lapsing_next_month']}")
    out.append("Activity:")
    if not statement["activity"]:
        out.append("  (none)")
    for day, kind, points in statement["activity"]:
        out.append(f"  {day.isoformat()}  {kind:<7}{points:>+7}")
    return "\n".join(out) + "\n"
EOF

cat > loyalty/partner_feed.py <<'EOF'
"""Nightly JSON feed for the fuel partner, who shows members their Tindle points at the pump.

Field names are part of the contract with the partner; do not rename them.
"""
import json

from loyalty import dates, tiers

AT_RISK_HORIZON = 90  # days

_QUERY = """
SELECT m.id AS member_id,
       COALESCE(SUM(l.points), 0) AS balance,
       COALESCE(SUM(CASE WHEN l.points > 0 THEN l.points ELSE 0 END), 0) AS lifetime_earned,
       COALESCE(SUM(CASE WHEN l.points > 0 AND l.valid_until >= :today AND l.valid_until <= :cutoff
                         THEN l.points ELSE 0 END), 0) AS at_risk_points
FROM members m
LEFT JOIN ledger l ON l.member_id = m.id
GROUP BY m.id
ORDER BY m.id
"""


def build(conn, on):
    cutoff = dates.add_days(on, AT_RISK_HORIZON)
    rows = conn.execute(_QUERY, {"today": on.isoformat(), "cutoff": cutoff.isoformat()}).fetchall()
    return {
        "generated_for": on.isoformat(),
        "horizon_days": AT_RISK_HORIZON,
        "members": [
            {
                "member_id": row["member_id"],
                "tier": tiers.progress(conn, row["member_id"], on).tier,
                "balance": row["balance"],
                "lifetime_earned": row["lifetime_earned"],
                "at_risk_points": row["at_risk_points"],
            }
            for row in rows
        ],
    }


def to_json(feed):
    return json.dumps(feed, indent=2, sort_keys=True) + "\n"
EOF

cat > loyalty/outbox.py <<'EOF'
"""Outgoing messages. A separate worker delivers them; this module only queues and lists."""
import sqlite3


def queue(conn, member_id, kind, dedupe_key, body, on):
    """Queue a message once per dedupe key. Returns False if it was already queued."""
    try:
        conn.execute("INSERT INTO outbox (member_id, kind, dedupe_key, body, created_on) VALUES (?, ?, ?, ?, ?)",
                     (member_id, kind, dedupe_key, body, on.isoformat()))
    except sqlite3.IntegrityError:
        return False
    return True


def list_messages(conn, kind=None):
    rows = conn.execute("SELECT * FROM outbox ORDER BY id").fetchall()
    return [
        {"id": row["id"], "member_id": row["member_id"], "kind": row["kind"], "body": row["body"],
         "created_on": row["created_on"]}
        for row in rows if kind is None or row["kind"] == kind
    ]
EOF

cat > loyalty/reminders.py <<'EOF'
"""Use-by reminders: a nudge two weeks before a member would lose points."""
from loyalty import dates, ledger, members, outbox, redemption

LEAD_DAYS = 14
KIND = "use_by"


def _due(conn, member_id, on):
    """(points, deadline) for the member's credits that run out within the lead time, or None."""
    credits = [entry for entry in ledger.entries_for(conn, member_id) if entry.points > 0]
    closing = [entry for entry in credits if 0 <= (entry.valid_until - on).days <= LEAD_DAYS]
    if not closing:
        return None
    return sum(entry.points for entry in closing), min(entry.valid_until for entry in closing)


def message(member, points, deadline):
    first_name = member.name.split()[0]
    worth = redemption.value_cents(points)
    return (f"Hi {first_name}, you have {points} points to use by {dates.long_form(deadline)}."
            f" That is {worth // 100}.{worth % 100:02d} off your next shop at Tindle Market.")


def run(conn, on):
    """Queue a reminder for every member with points about to run out. Returns how many were queued."""
    queued = 0
    for member in members.list_all(conn):
        due = _due(conn, member.id, on)
        if due is None:
            continue
        points, deadline = due
        key = f"{KIND}:{member.id}:{deadline.isoformat()}"
        if outbox.queue(conn, member.id, KIND, key, message(member, points, deadline), on):
            queued += 1
    return queued
EOF

cat > loyalty/service.py <<'EOF'
"""The facade the CLI uses. Each function is one transaction: it commits, or rolls back on error."""
from loyalty import dates, earning, expiry, ledger, members, orders, outbox, partner_feed, receipt, redemption
from loyalty import reminders, statement, tiers
from loyalty.errors import ValidationError


def enroll(conn, name, email, on):
    with conn:
        return members.enroll(conn, name, email, on)


def place_order(conn, member_id, on, lines, store="online"):
    """Record an order and credit its points at the tier the member held before it."""
    with conn:
        member = members.get(conn, member_id)
        expiry.sweep_member(conn, member.id, on)
        tier = tiers.progress(conn, member.id, on).tier
        order = orders.create(conn, member.id, on, lines, store)
        points = earning.points_for(order.lines, tier)
        if points:
            ledger.post(conn, member.id, "earn", points, on, valid_until=dates.validity_end(on), order_id=order.id)
        return order


def redeem(conn, member_id, points, on):
    """Returns (value in cents, balance afterwards)."""
    with conn:
        member = members.get(conn, member_id)
        expiry.sweep_member(conn, member.id, on)
        value = redemption.redeem(conn, member.id, points, on)
        return value, ledger.balance(conn, member.id)


def grant_bonus(conn, member_id, points, on, note=""):
    if not isinstance(points, int) or isinstance(points, bool) or points <= 0:
        raise ValidationError("a bonus must be a positive whole number of points")
    with conn:
        member = members.get(conn, member_id)
        ledger.post(conn, member.id, "bonus", points, on, valid_until=dates.validity_end(on), note=note)
        return ledger.balance(conn, member.id)


def sweep(conn, on):
    with conn:
        return expiry.sweep(conn, on)


def balance(conn, member_id):
    return ledger.balance(conn, members.get(conn, member_id).id)


def receipt_text(conn, order_id):
    return receipt.render(receipt.build(conn, order_id))


def statement_text(conn, member_id, year, month):
    return statement.render(statement.build(conn, member_id, year, month))


def feed_json(conn, on):
    return partner_feed.to_json(partner_feed.build(conn, on))


def send_reminders(conn, on):
    with conn:
        return reminders.run(conn, on)


def outbox_messages(conn, kind=None):
    return outbox.list_messages(conn, kind)
EOF

cat > loyalty/cli.py <<'EOF'
"""python3 -m loyalty [--db PATH] <command> ...

Every command that depends on the date takes --on YYYY-MM-DD.
"""
import argparse
import json
import os
import sys

from loyalty import dates, db, money, orders, service
from loyalty.errors import LoyaltyError


def _parser():
    parser = argparse.ArgumentParser(prog="loyalty", description="Tindle Market Rewards")
    parser.add_argument("--db", default=os.environ.get("LOYALTY_DB", "loyalty.db"), help="SQLite file")
    commands = parser.add_subparsers(dest="command", required=True)

    enroll = commands.add_parser("enroll", help="add a member")
    enroll.add_argument("--name", required=True)
    enroll.add_argument("--email", required=True)
    enroll.add_argument("--on", required=True)

    order = commands.add_parser("order", help="record an order and credit its points")
    order.add_argument("--member", required=True)
    order.add_argument("--on", required=True)
    order.add_argument("--line", action="append", required=True, metavar="CATEGORY:AMOUNT")
    order.add_argument("--store", default="online")

    redeem = commands.add_parser("redeem", help="spend points")
    redeem.add_argument("--member", required=True)
    redeem.add_argument("--points", required=True, type=int)
    redeem.add_argument("--on", required=True)

    bonus = commands.add_parser("bonus", help="grant bonus points")
    bonus.add_argument("--member", required=True)
    bonus.add_argument("--points", required=True, type=int)
    bonus.add_argument("--on", required=True)
    bonus.add_argument("--note", default="")

    sweep = commands.add_parser("sweep", help="expire points past their last valid day")
    sweep.add_argument("--on", required=True)

    balance = commands.add_parser("balance", help="print a member's balance")
    balance.add_argument("--member", required=True)

    receipt = commands.add_parser("receipt", help="print an order's receipt")
    receipt.add_argument("--order", required=True)

    statement = commands.add_parser("statement", help="print a member's monthly statement")
    statement.add_argument("--member", required=True)
    statement.add_argument("--month", required=True, metavar="YYYY-MM")

    feed = commands.add_parser("feed", help="print the partner feed as JSON")
    feed.add_argument("--on", required=True)

    remind = commands.add_parser("remind", help="queue use-by reminders")
    remind.add_argument("--on", required=True)

    outbox = commands.add_parser("outbox", help="print queued messages as JSON")
    outbox.add_argument("--kind")
    return parser


def _run(conn, args):
    if args.command == "enroll":
        return service.enroll(conn, args.name, args.email, dates.parse(args.on)).id
    if args.command == "order":
        lines = [orders.parse_line(text) for text in args.line]
        return service.place_order(conn, args.member, dates.parse(args.on), lines, args.store).id
    if args.command == "redeem":
        value, balance = service.redeem(conn, args.member, args.points, dates.parse(args.on))
        return f"redeemed {args.points} points worth {money.to_text(value)}; balance {balance}"
    if args.command == "bonus":
        balance = service.grant_bonus(conn, args.member, args.points, dates.parse(args.on), args.note)
        return f"granted {args.points} points; balance {balance}"
    if args.command == "sweep":
        points, affected = service.sweep(conn, dates.parse(args.on))
        return f"expired {points} points across {affected} members"
    if args.command == "balance":
        return str(service.balance(conn, args.member))
    if args.command == "receipt":
        return service.receipt_text(conn, args.order).rstrip("\n")
    if args.command == "statement":
        year, month = dates.parse_month(args.month)
        return service.statement_text(conn, args.member, year, month).rstrip("\n")
    if args.command == "feed":
        return service.feed_json(conn, dates.parse(args.on)).rstrip("\n")
    if args.command == "remind":
        return f"queued {service.send_reminders(conn, dates.parse(args.on))} reminders"
    if args.command == "outbox":
        return json.dumps(service.outbox_messages(conn, args.kind), indent=2)
    raise LoyaltyError(f"unknown command: {args.command}")


def main(argv=None):
    args = _parser().parse_args(argv)
    conn = db.connect(args.db)
    try:
        print(_run(conn, args))
    except LoyaltyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    finally:
        conn.close()
    return 0
EOF

: > tests/__init__.py

cat > tests/helpers.py <<'EOF'
"""Shared fixtures: an in-memory database and short ways to fill it."""
import datetime

from loyalty import db, members, service
from loyalty.models import OrderLine

D = datetime.date.fromisoformat


def fresh():
    return db.connect(":memory:")


def member(conn, number=1, joined="2025-01-05"):
    return members.enroll(conn, f"Member {number}", f"member{number}@example.invalid", D(joined))


def order(conn, member_id, on, *lines):
    """order(conn, 'M0001', '2025-03-10', ('grocery', 12000)) -> Order"""
    return service.place_order(conn, member_id, D(on), [OrderLine(category, cents) for category, cents in lines])
EOF

cat > tests/test_dates.py <<'EOF'
import unittest

from loyalty import dates
from loyalty.errors import ValidationError
from tests.helpers import D


class DatesTest(unittest.TestCase):
    def test_parse_accepts_iso_dates(self):
        self.assertEqual(dates.parse("2026-03-12"), D("2026-03-12"))

    def test_parse_refuses_other_text(self):
        for text in ("12/03/2026", "2026-13-01", "", None):
            with self.assertRaises(ValidationError):
                dates.parse(text)

    def test_parse_month(self):
        self.assertEqual(dates.parse_month("2026-02"), (2026, 2))
        with self.assertRaises(ValidationError):
            dates.parse_month("2026-00")
        with self.assertRaises(ValidationError):
            dates.parse_month("February")

    def test_month_end_knows_leap_years(self):
        self.assertEqual(dates.month_end(2024, 2), D("2024-02-29"))
        self.assertEqual(dates.month_end(2026, 2), D("2026-02-28"))

    def test_following_month_rolls_over_the_year(self):
        self.assertEqual(dates.following_month(2026, 3), (2026, 4))
        self.assertEqual(dates.following_month(2025, 12), (2026, 1))

    def test_validity_ends_at_month_end_a_year_on(self):
        self.assertEqual(dates.validity_end(D("2025-03-10")), D("2026-03-31"))
        self.assertEqual(dates.validity_end(D("2025-03-31")), D("2026-03-31"))
        self.assertEqual(dates.validity_end(D("2023-02-01")), D("2024-02-29"))

    def test_long_form_has_no_leading_zero(self):
        self.assertEqual(dates.long_form(D("2026-03-05")), "5 March 2026")

    def test_month_label(self):
        self.assertEqual(dates.month_label(2026, 2), "February 2026")
EOF

cat > tests/test_money.py <<'EOF'
import unittest

from loyalty import money
from loyalty.errors import ValidationError


class MoneyTest(unittest.TestCase):
    def test_to_cents(self):
        self.assertEqual(money.to_cents("12.50"), 1250)
        self.assertEqual(money.to_cents("12"), 1200)
        self.assertEqual(money.to_cents(" 0.05 "), 5)

    def test_to_cents_refuses_bad_amounts(self):
        for text in ("12.5", "-3.00", "abc", "", "1,000.00", None, 12.5):
            with self.assertRaises(ValidationError):
                money.to_cents(text)

    def test_to_text(self):
        self.assertEqual(money.to_text(1250), "12.50")
        self.assertEqual(money.to_text(5), "0.05")
        self.assertEqual(money.to_text(32000), "320.00")
EOF

cat > tests/test_members_orders.py <<'EOF'
import unittest

from loyalty import members, orders
from loyalty.errors import NotFound, ValidationError
from loyalty.models import OrderLine
from tests.helpers import D, fresh, member


class MembersTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()

    def test_enroll_numbers_members_in_order(self):
        self.assertEqual(member(self.conn, 1).id, "M0001")
        self.assertEqual(member(self.conn, 2).id, "M0002")

    def test_enroll_normalises_email(self):
        enrolled = members.enroll(self.conn, " Lee Marsh ", "Lee@Example.Invalid", D("2025-01-05"))
        self.assertEqual((enrolled.name, enrolled.email), ("Lee Marsh", "lee@example.invalid"))

    def test_enroll_refuses_bad_input(self):
        for name, email in (("", "a@example.invalid"), ("Lee", "nobody"), ("Lee", "@example.invalid")):
            with self.assertRaises(ValidationError):
                members.enroll(self.conn, name, email, D("2025-01-05"))

    def test_enroll_refuses_a_second_account_for_one_email(self):
        member(self.conn, 1)
        with self.assertRaises(ValidationError):
            member(self.conn, 1)

    def test_get_unknown_member(self):
        with self.assertRaises(NotFound):
            members.get(self.conn, "M0404")


class OrdersTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def test_parse_line(self):
        self.assertEqual(orders.parse_line("Fresh:12.50"), OrderLine("fresh", 1250))
        with self.assertRaises(ValidationError):
            orders.parse_line("fresh 12.50")

    def test_create_and_read_back(self):
        lines = [OrderLine("grocery", 1999), OrderLine("fresh", 501)]
        created = orders.create(self.conn, self.member.id, D("2025-03-10"), lines, store="harbour")
        self.assertEqual(created.id, "ORD-0001")
        self.assertEqual(orders.get(self.conn, "ORD-0001"), created)
        self.assertEqual(created.total_cents, 2500)

    def test_create_refuses_bad_orders(self):
        for lines in ([], [OrderLine("petrol", 100)], [OrderLine("grocery", 0)]):
            with self.assertRaises(ValidationError):
                orders.create(self.conn, self.member.id, D("2025-03-10"), lines)

    def test_get_unknown_order(self):
        with self.assertRaises(NotFound):
            orders.get(self.conn, "ORD-0404")
EOF

cat > tests/test_earning.py <<'EOF'
import unittest

from loyalty import earning
from loyalty.errors import ValidationError
from loyalty.models import OrderLine


class EarningTest(unittest.TestCase):
    def test_one_point_per_full_unit(self):
        self.assertEqual(earning.base_points([OrderLine("grocery", 1999)]), 19)

    def test_fresh_earns_double(self):
        self.assertEqual(earning.base_points([OrderLine("fresh", 1050)]), 20)

    def test_giftcards_and_tobacco_earn_nothing(self):
        self.assertEqual(earning.base_points([OrderLine("giftcard", 5000), OrderLine("tobacco", 2000)]), 0)

    def test_cents_add_up_within_a_category(self):
        self.assertEqual(earning.base_points([OrderLine("grocery", 150), OrderLine("grocery", 150)]), 3)

    def test_cents_do_not_carry_between_categories(self):
        self.assertEqual(earning.base_points([OrderLine("grocery", 150), OrderLine("bakery", 150)]), 2)

    def test_unknown_category(self):
        with self.assertRaises(ValidationError):
            earning.base_points([OrderLine("petrol", 1000)])

    def test_tier_multiplier(self):
        lines = [OrderLine("grocery", 4000)]
        self.assertEqual(earning.points_for(lines, "Bronze"), 40)
        self.assertEqual(earning.points_for(lines, "Silver"), 50)
        self.assertEqual(earning.points_for(lines, "Gold"), 60)

    def test_multiplied_points_round_down(self):
        self.assertEqual(earning.points_for([OrderLine("grocery", 300)], "Silver"), 3)
        self.assertEqual(earning.points_for([OrderLine("grocery", 300)], "Gold"), 4)
EOF

cat > tests/test_tiers.py <<'EOF'
import unittest

from loyalty import ledger, tiers
from loyalty.errors import ValidationError
from tests.helpers import D, fresh, member


class TiersTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def earn(self, points, on, kind="earn"):
        ledger.post(self.conn, self.member.id, kind, points, D(on), valid_until=D("2030-01-31"))

    def test_thresholds(self):
        self.assertEqual([tiers.tier_for(p) for p in (0, 499, 500, 1999, 2000)],
                         ["Bronze", "Bronze", "Silver", "Silver", "Gold"])

    def test_multiplier_for_unknown_tier(self):
        with self.assertRaises(ValidationError):
            tiers.multiplier_percent("Platinum")

    def test_qualifying_points_cover_the_past_365_days(self):
        self.earn(100, "2025-03-12")
        self.earn(200, "2025-03-13")
        self.earn(300, "2026-03-12")
        self.earn(400, "2026-03-13")
        self.assertEqual(tiers.qualifying_points(self.conn, self.member.id, D("2026-03-12")), 500)

    def test_bonus_points_do_not_qualify(self):
        self.earn(450, "2026-01-10")
        self.earn(100, "2026-01-11", kind="bonus")
        self.assertEqual(tiers.progress(self.conn, self.member.id, D("2026-02-01")).tier, "Bronze")

    def test_spending_points_does_not_lower_the_tier(self):
        self.earn(600, "2026-01-10")
        ledger.post(self.conn, self.member.id, "redeem", -400, D("2026-01-20"))
        progress = tiers.progress(self.conn, self.member.id, D("2026-02-01"))
        self.assertEqual((progress.tier, progress.qualifying_points), ("Silver", 600))

    def test_progress_names_the_next_tier(self):
        self.earn(120, "2026-01-10")
        progress = tiers.progress(self.conn, self.member.id, D("2026-02-01"))
        self.assertEqual((progress.tier, progress.next_tier, progress.points_to_next), ("Bronze", "Silver", 380))

    def test_progress_at_the_top_tier(self):
        self.earn(2500, "2026-01-10")
        progress = tiers.progress(self.conn, self.member.id, D("2026-02-01"))
        self.assertEqual((progress.tier, progress.next_tier, progress.points_to_next), ("Gold", None, 0))
EOF

cat > tests/test_ledger.py <<'EOF'
import unittest

from loyalty import ledger
from loyalty.errors import ValidationError
from tests.helpers import D, fresh, member


class LedgerTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def test_post_and_read_back(self):
        ledger.post(self.conn, self.member.id, "earn", 120, D("2025-03-10"), valid_until=D("2026-03-31"),
                    order_id="ORD-0001")
        (entry,) = ledger.entries_for(self.conn, self.member.id)
        self.assertEqual((entry.kind, entry.points, entry.occurred_on, entry.valid_until, entry.order_id),
                         ("earn", 120, D("2025-03-10"), D("2026-03-31"), "ORD-0001"))

    def test_credits_need_positive_points_and_a_last_valid_day(self):
        with self.assertRaises(ValidationError):
            ledger.post(self.conn, self.member.id, "earn", 0, D("2025-03-10"), valid_until=D("2026-03-31"))
        with self.assertRaises(ValidationError):
            ledger.post(self.conn, self.member.id, "bonus", 50, D("2025-03-10"))

    def test_debits_need_negative_points(self):
        with self.assertRaises(ValidationError):
            ledger.post(self.conn, self.member.id, "redeem", 50, D("2025-03-10"))
        with self.assertRaises(ValidationError):
            ledger.post(self.conn, self.member.id, "expire", -50, D("2025-03-10"), valid_until=D("2026-03-31"))

    def test_unknown_kind(self):
        with self.assertRaises(ValidationError):
            ledger.post(self.conn, self.member.id, "gift", 50, D("2025-03-10"), valid_until=D("2026-03-31"))

    def test_balance_adds_credits_and_debits(self):
        ledger.post(self.conn, self.member.id, "earn", 120, D("2025-03-10"), valid_until=D("2026-03-31"))
        ledger.post(self.conn, self.member.id, "redeem", -70, D("2025-04-01"))
        self.assertEqual(ledger.balance(self.conn, self.member.id), 50)
        self.assertEqual(ledger.balance(self.conn, self.member.id, upto=D("2025-03-31")), 120)

    def test_entries_are_per_member(self):
        other = member(self.conn, 2)
        ledger.post(self.conn, other.id, "earn", 10, D("2025-03-10"), valid_until=D("2026-03-31"))
        self.assertEqual(ledger.entries_for(self.conn, self.member.id), ())

    def test_earned_on_order(self):
        ledger.post(self.conn, self.member.id, "earn", 40, D("2025-03-10"), valid_until=D("2026-03-31"),
                    order_id="ORD-0007")
        self.assertEqual(ledger.earned_on_order(self.conn, "ORD-0007"), 40)
        self.assertEqual(ledger.earned_on_order(self.conn, "ORD-0008"), 0)
EOF

cat > tests/test_lots.py <<'EOF'
import unittest

from loyalty import ledger, lots
from tests.helpers import D, fresh, member


class LotsTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def credit(self, points, on, until, kind="earn"):
        return ledger.post(self.conn, self.member.id, kind, points, D(on), valid_until=D(until))

    def remaining(self, upto=None):
        return [(lot.valid_until.isoformat(), lot.remaining) for lot in lots.open_lots(self.conn, self.member.id, upto)]

    def test_untouched_credits_are_whole(self):
        self.credit(120, "2025-03-10", "2026-03-31")
        self.credit(80, "2025-09-15", "2026-09-30")
        self.assertEqual(self.remaining(), [("2026-03-31", 120), ("2026-09-30", 80)])

    def test_spending_uses_the_nearest_last_valid_day_first(self):
        self.credit(80, "2025-09-15", "2026-09-30")
        self.credit(120, "2025-03-10", "2026-03-31")
        ledger.post(self.conn, self.member.id, "redeem", -100, D("2026-01-05"))
        self.assertEqual(self.remaining(), [("2026-03-31", 20), ("2026-09-30", 80)])

    def test_spending_can_run_through_several_credits(self):
        self.credit(50, "2025-03-02", "2026-03-31")
        self.credit(70, "2025-04-10", "2026-04-30")
        ledger.post(self.conn, self.member.id, "redeem", -80, D("2026-02-01"))
        self.assertEqual(self.remaining(), [("2026-04-30", 40)])

    def test_bonus_points_are_spent_like_earned_points(self):
        self.credit(30, "2025-03-10", "2026-03-31", kind="bonus")
        self.credit(40, "2025-05-10", "2026-05-31")
        ledger.post(self.conn, self.member.id, "redeem", -35, D("2026-01-05"))
        self.assertEqual(self.remaining(), [("2026-05-31", 35)])

    def test_upto_ignores_later_entries(self):
        self.credit(120, "2025-03-10", "2026-03-31")
        ledger.post(self.conn, self.member.id, "redeem", -100, D("2026-01-05"))
        self.assertEqual(self.remaining(upto=D("2025-12-31")), [("2026-03-31", 120)])

    def test_spendable_leaves_out_credits_past_their_last_valid_day(self):
        self.credit(120, "2025-03-10", "2026-03-31")
        self.credit(80, "2025-09-15", "2026-09-30")
        self.assertEqual(lots.spendable(self.conn, self.member.id, D("2026-03-31")), 200)
        self.assertEqual(lots.spendable(self.conn, self.member.id, D("2026-04-01")), 80)

    def test_no_entries(self):
        self.assertEqual(lots.open_lots(self.conn, self.member.id), ())
EOF

cat > tests/test_redemption_expiry.py <<'EOF'
import unittest

from loyalty import expiry, ledger, lots, redemption, service
from loyalty.errors import InsufficientPoints, NotFound, ValidationError
from tests.helpers import D, fresh, member, order


class RedemptionTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))

    def test_redeem_returns_the_value_and_lowers_the_balance(self):
        self.assertEqual(redemption.redeem(self.conn, self.member.id, 50, D("2025-04-01")), 50)
        self.assertEqual(ledger.balance(self.conn, self.member.id), 70)

    def test_value_of_points(self):
        self.assertEqual(redemption.value_cents(250), 250)

    def test_cannot_spend_more_than_held(self):
        with self.assertRaises(InsufficientPoints):
            redemption.redeem(self.conn, self.member.id, 121, D("2025-04-01"))

    def test_cannot_spend_points_past_their_last_valid_day(self):
        with self.assertRaises(InsufficientPoints):
            redemption.redeem(self.conn, self.member.id, 10, D("2026-04-01"))

    def test_refuses_bad_point_counts(self):
        for points in (0, -5, 2.5, "10", True):
            with self.assertRaises(ValidationError):
                redemption.redeem(self.conn, self.member.id, points, D("2025-04-01"))

    def test_service_redeem_reports_the_new_balance(self):
        self.assertEqual(service.redeem(self.conn, self.member.id, 100, D("2025-04-01")), (100, 20))

    def test_service_redeem_for_unknown_member(self):
        with self.assertRaises(NotFound):
            service.redeem(self.conn, "M0404", 10, D("2025-04-01"))


class ExpiryTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))
        order(self.conn, self.member.id, "2025-09-15", ("grocery", 8000))

    def test_nothing_expires_on_the_last_valid_day(self):
        self.assertEqual(expiry.sweep_member(self.conn, self.member.id, D("2026-03-31")), 0)

    def test_unspent_points_expire_the_day_after(self):
        self.assertEqual(expiry.sweep_member(self.conn, self.member.id, D("2026-04-01")), 120)
        self.assertEqual(ledger.balance(self.conn, self.member.id), 80)

    def test_only_what_was_left_expires(self):
        redemption.redeem(self.conn, self.member.id, 100, D("2026-01-05"))
        self.assertEqual(expiry.sweep_member(self.conn, self.member.id, D("2026-04-01")), 20)
        self.assertEqual([lot.remaining for lot in lots.open_lots(self.conn, self.member.id)], [80])

    def test_sweeping_twice_expires_nothing_more(self):
        expiry.sweep_member(self.conn, self.member.id, D("2026-04-01"))
        self.assertEqual(expiry.sweep_member(self.conn, self.member.id, D("2026-04-02")), 0)

    def test_sweep_counts_points_and_members(self):
        other = member(self.conn, 2)
        order(self.conn, other.id, "2025-11-02", ("grocery", 5000))
        self.assertEqual(service.sweep(self.conn, D("2026-04-01")), (120, 1))

    def test_an_order_sweeps_the_member_first(self):
        order(self.conn, self.member.id, "2026-04-02", ("grocery", 1000))
        kinds = [entry.kind for entry in ledger.entries_for(self.conn, self.member.id)]
        self.assertEqual(kinds, ["earn", "earn", "expire", "earn"])
EOF

cat > tests/test_service_orders.py <<'EOF'
import unittest

from loyalty import ledger, service
from loyalty.errors import NotFound, ValidationError
from tests.helpers import D, fresh, member, order


class PlaceOrderTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def test_order_credits_points_valid_for_twelve_months(self):
        placed = order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))
        (entry,) = ledger.entries_for(self.conn, self.member.id)
        self.assertEqual((entry.kind, entry.points, entry.valid_until, entry.order_id),
                         ("earn", 120, D("2026-03-31"), placed.id))

    def test_order_earns_at_the_tier_held_before_it(self):
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 60000))
        order(self.conn, self.member.id, "2025-03-11", ("grocery", 4000))
        self.assertEqual([entry.points for entry in ledger.entries_for(self.conn, self.member.id)], [600, 50])

    def test_order_that_earns_nothing_posts_nothing(self):
        order(self.conn, self.member.id, "2025-03-10", ("giftcard", 5000))
        self.assertEqual(ledger.entries_for(self.conn, self.member.id), ())

    def test_order_for_unknown_member(self):
        with self.assertRaises(NotFound):
            order(self.conn, "M0404", "2025-03-10", ("grocery", 1000))

    def test_failed_order_leaves_nothing_behind(self):
        with self.assertRaises(ValidationError):
            order(self.conn, self.member.id, "2025-03-10", ("grocery", 1000), ("petrol", 1000))
        self.assertEqual(self.conn.execute("SELECT COUNT(*) FROM orders").fetchone()[0], 0)

    def test_bonus_is_spendable_and_valid_for_twelve_months(self):
        self.assertEqual(service.grant_bonus(self.conn, self.member.id, 75, D("2025-06-20"), "apology"), 75)
        (entry,) = ledger.entries_for(self.conn, self.member.id)
        self.assertEqual((entry.kind, entry.valid_until, entry.note), ("bonus", D("2026-06-30"), "apology"))

    def test_bonus_refuses_bad_point_counts(self):
        for points in (0, -1, 1.5):
            with self.assertRaises(ValidationError):
                service.grant_bonus(self.conn, self.member.id, points, D("2025-06-20"))
EOF

cat > tests/test_receipt.py <<'EOF'
import unittest

from loyalty import receipt, service
from loyalty.errors import NotFound
from tests.helpers import D, fresh, member, order


class ReceiptTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)

    def test_receipt_shows_the_order_and_the_points_it_earned(self):
        placed = order(self.conn, self.member.id, "2025-03-10", ("grocery", 1999), ("fresh", 501))
        built = receipt.build(self.conn, placed.id)
        self.assertEqual((built["total_cents"], built["points_earned"], built["balance"]), (2500, 29, 29))
        self.assertEqual(built["lines"], (("grocery", 1999), ("fresh", 501)))

    def test_receipt_shows_tier_progress(self):
        placed = order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))
        built = receipt.build(self.conn, placed.id)
        self.assertEqual((built["tier"], built["next_tier"], built["points_to_next"]), ("Bronze", "Silver", 380))

    def test_points_inside_the_notice_period_are_shown_as_expiring(self):
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 6000))
        order(self.conn, self.member.id, "2025-04-12", ("grocery", 2500))
        placed = order(self.conn, self.member.id, "2026-03-12", ("grocery", 1000))
        self.assertEqual(receipt.build(self.conn, placed.id)["expiring_soon"], 60)

    def test_notice_period_is_thirty_days_inclusive(self):
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 6000))
        early = order(self.conn, self.member.id, "2026-02-28", ("grocery", 1000))
        on_time = order(self.conn, self.member.id, "2026-03-01", ("grocery", 1000))
        self.assertEqual(receipt.build(self.conn, early.id)["expiring_soon"], 0)
        self.assertEqual(receipt.build(self.conn, on_time.id)["expiring_soon"], 60)

    def test_rendered_receipt(self):
        placed = order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))
        self.assertEqual(service.receipt_text(self.conn, placed.id), (
            "Tindle Market\n"
            "Receipt ORD-0001  2025-03-10  store: online\n"
            "Member: M0001 Member 1\n"
            "  grocery         120.00\n"
            "  Total           120.00\n"
            "Points earned on this order: 120\n"
            "Points balance: 120\n"
            "Tier: Bronze\n"
            "Points to Silver: 380\n"
            "Points expiring in the next 30 days: 0\n"))

    def test_rendered_receipt_at_the_top_tier(self):
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 250000))
        placed = order(self.conn, self.member.id, "2025-03-11", ("grocery", 1000))
        self.assertIn("Tier: Gold\nTop tier reached\n", service.receipt_text(self.conn, placed.id))

    def test_receipt_for_unknown_order(self):
        with self.assertRaises(NotFound):
            receipt.build(self.conn, "ORD-0404")
EOF

cat > tests/test_statement.py <<'EOF'
import unittest

from loyalty import service, statement
from loyalty.errors import NotFound
from tests.helpers import D, fresh, member, order


class StatementTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))
        order(self.conn, self.member.id, "2025-04-12", ("grocery", 8000))
        service.grant_bonus(self.conn, self.member.id, 25, D("2025-04-20"), "apology")

    def test_opening_activity_and_closing(self):
        service.redeem(self.conn, self.member.id, 50, D("2025-04-25"))
        built = statement.build(self.conn, self.member.id, 2025, 4)
        self.assertEqual((built["opening"], built["closing"]), (120, 175))
        self.assertEqual(built["totals"], {"earn": 80, "bonus": 25, "redeem": 50, "expire": 0})
        self.assertEqual([kind for _, kind, _ in built["activity"]], ["earn", "bonus", "redeem"])

    def test_statement_stops_at_the_month_end(self):
        service.redeem(self.conn, self.member.id, 50, D("2025-05-02"))
        self.assertEqual(statement.build(self.conn, self.member.id, 2025, 4)["closing"], 225)

    def test_expired_points_are_listed(self):
        service.sweep(self.conn, D("2026-04-01"))
        built = statement.build(self.conn, self.member.id, 2026, 4)
        self.assertEqual((built["totals"]["expire"], built["closing"]), (120, 105))

    def test_points_that_run_out_next_month_are_announced(self):
        self.assertEqual(statement.build(self.conn, self.member.id, 2026, 2)["lapsing_next_month"], 120)
        self.assertEqual(statement.build(self.conn, self.member.id, 2026, 3)["lapsing_next_month"], 105)
        self.assertEqual(statement.build(self.conn, self.member.id, 2026, 1)["lapsing_next_month"], 0)

    def test_december_statement_looks_at_january(self):
        order(self.conn, self.member.id, "2025-01-15", ("grocery", 3000))
        self.assertEqual(statement.build(self.conn, self.member.id, 2025, 12)["lapsing_next_month"], 30)

    def test_rendered_statement(self):
        self.assertEqual(service.statement_text(self.conn, self.member.id, 2025, 4), (
            "Tindle Market Rewards: statement for April 2025\n"
            "Member: M0001 Member 1\n"
            "Opening balance: 120\n"
            "Earned: 80\n"
            "Bonus: 25\n"
            "Redeemed: 0\n"
            "Expired: 0\n"
            "Closing balance: 225\n"
            "Tier at month end: Bronze\n"
            "Points due to lapse next month: 0\n"
            "Activity:\n"
            "  2025-04-12  earn       +80\n"
            "  2025-04-20  bonus      +25\n"))

    def test_quiet_month(self):
        self.assertIn("Activity:\n  (none)\n", service.statement_text(self.conn, self.member.id, 2025, 6))

    def test_statement_for_unknown_member(self):
        with self.assertRaises(NotFound):
            statement.build(self.conn, "M0404", 2025, 4)
EOF

cat > tests/test_partner_feed.py <<'EOF'
import json
import unittest

from loyalty import partner_feed, service
from tests.helpers import D, fresh, member, order


class PartnerFeedTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.first = member(self.conn, 1)
        self.second = member(self.conn, 2)
        order(self.conn, self.first.id, "2025-03-10", ("grocery", 60000))
        order(self.conn, self.first.id, "2025-08-01", ("grocery", 4000))

    def rows(self, on):
        return {row["member_id"]: row for row in partner_feed.build(self.conn, D(on))["members"]}

    def test_every_member_is_listed_even_without_points(self):
        self.assertEqual(self.rows("2025-09-01")[self.second.id],
                         {"member_id": "M0002", "tier": "Bronze", "balance": 0, "lifetime_earned": 0,
                          "at_risk_points": 0})

    def test_balance_and_lifetime_points(self):
        service.redeem(self.conn, self.first.id, 150, D("2025-08-10"))
        row = self.rows("2025-09-01")[self.first.id]
        self.assertEqual((row["balance"], row["lifetime_earned"], row["tier"]), (500, 650, "Silver"))

    def test_points_inside_the_horizon_are_at_risk(self):
        self.assertEqual(self.rows("2025-12-30")[self.first.id]["at_risk_points"], 0)
        self.assertEqual(self.rows("2025-12-31")[self.first.id]["at_risk_points"], 600)
        self.assertEqual(self.rows("2026-07-01")[self.first.id]["at_risk_points"], 50)

    def test_feed_header(self):
        feed = partner_feed.build(self.conn, D("2025-09-01"))
        self.assertEqual((feed["generated_for"], feed["horizon_days"]), ("2025-09-01", 90))

    def test_json_is_stable(self):
        text = service.feed_json(self.conn, D("2025-09-01"))
        self.assertEqual(json.loads(text), partner_feed.build(self.conn, D("2025-09-01")))
        self.assertEqual(text, service.feed_json(self.conn, D("2025-09-01")))
EOF

cat > tests/test_reminders.py <<'EOF'
import unittest

from loyalty import outbox, reminders, service
from tests.helpers import D, fresh, member, order


class RemindersTest(unittest.TestCase):
    def setUp(self):
        self.conn = fresh()
        self.member = member(self.conn)
        order(self.conn, self.member.id, "2025-03-10", ("grocery", 12000))

    def bodies(self):
        return [message["body"] for message in outbox.list_messages(self.conn, reminders.KIND)]

    def test_reminder_goes_out_two_weeks_before(self):
        self.assertEqual(service.send_reminders(self.conn, D("2026-03-16")), 0)
        self.assertEqual(service.send_reminders(self.conn, D("2026-03-17")), 1)
        self.assertEqual(self.bodies(), ["Hi Member, you have 120 points to use by 31 March 2026."
                                         " That is 1.20 off your next shop at Tindle Market."])

    def test_reminder_is_sent_once(self):
        service.send_reminders(self.conn, D("2026-03-17"))
        self.assertEqual(service.send_reminders(self.conn, D("2026-03-18")), 0)
        self.assertEqual(len(self.bodies()), 1)

    def test_no_reminder_after_the_last_valid_day(self):
        self.assertEqual(service.send_reminders(self.conn, D("2026-04-01")), 0)

    def test_credits_that_run_out_together_share_one_reminder(self):
        service.grant_bonus(self.conn, self.member.id, 30, D("2025-03-25"))
        service.send_reminders(self.conn, D("2026-03-20"))
        self.assertIn("you have 150 points to use by 31 March 2026", self.bodies()[0])

    def test_members_without_points_get_nothing(self):
        member(self.conn, 2)
        service.send_reminders(self.conn, D("2026-03-20"))
        self.assertEqual([message["member_id"] for message in outbox.list_messages(self.conn)], ["M0001"])

    def test_outbox_filters_by_kind(self):
        service.send_reminders(self.conn, D("2026-03-20"))
        self.assertEqual(outbox.list_messages(self.conn, "welcome"), [])
        self.assertEqual(outbox.list_messages(self.conn)[0]["created_on"], "2026-03-20")
EOF

cat > tests/test_cli.py <<'EOF'
import contextlib
import io
import json
import os
import tempfile
import unittest

from loyalty.cli import main


class CliTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.db = os.path.join(folder.name, "loyalty.db")

    def run_cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = main(["--db", self.db, *args])
        return status, out.getvalue(), err.getvalue()

    def ok(self, *args):
        status, out, err = self.run_cli(*args)
        self.assertEqual((status, err), (0, ""))
        return out.strip()

    def enroll(self):
        return self.ok("enroll", "--name", "Sam Ortega", "--email", "sam@example.invalid", "--on", "2025-01-05")

    def test_enroll_order_and_balance(self):
        self.assertEqual(self.enroll(), "M0001")
        placed = self.ok("order", "--member", "M0001", "--on", "2025-03-10", "--line", "grocery:19.99",
                         "--line", "fresh:5.01")
        self.assertEqual(placed, "ORD-0001")
        self.assertEqual(self.ok("balance", "--member", "M0001"), "29")

    def test_redeem_and_bonus(self):
        self.enroll()
        self.ok("order", "--member", "M0001", "--on", "2025-03-10", "--line", "grocery:120.00")
        self.assertEqual(self.ok("redeem", "--member", "M0001", "--points", "50", "--on", "2025-04-01"),
                         "redeemed 50 points worth 0.50; balance 70")
        self.assertEqual(self.ok("bonus", "--member", "M0001", "--points", "30", "--on", "2025-04-02"),
                         "granted 30 points; balance 100")

    def test_receipt_and_statement(self):
        self.enroll()
        self.ok("order", "--member", "M0001", "--on", "2025-03-10", "--line", "grocery:120.00", "--store", "harbour")
        self.assertIn("Receipt ORD-0001  2025-03-10  store: harbour", self.ok("receipt", "--order", "ORD-0001"))
        self.assertIn("statement for March 2025", self.ok("statement", "--member", "M0001", "--month", "2025-03"))

    def test_sweep_feed_and_reminders(self):
        self.enroll()
        self.ok("order", "--member", "M0001", "--on", "2025-03-10", "--line", "grocery:120.00")
        self.assertEqual(self.ok("remind", "--on", "2026-03-20"), "queued 1 reminders")
        self.assertEqual(len(json.loads(self.ok("outbox", "--kind", "use_by"))), 1)
        self.assertEqual(self.ok("sweep", "--on", "2026-04-01"), "expired 120 points across 1 members")
        self.assertEqual(json.loads(self.ok("feed", "--on", "2026-04-01"))["members"][0]["balance"], 0)

    def test_domain_errors_exit_with_status_2(self):
        status, out, err = self.run_cli("balance", "--member", "M0404")
        self.assertEqual((status, out, err), (2, "", "error: no member M0404\n"))

    def test_bad_dates_are_refused(self):
        status, _, err = self.run_cli("sweep", "--on", "yesterday")
        self.assertEqual(status, 2)
        self.assertIn("not a date", err)

    def test_overspending_is_refused_and_changes_nothing(self):
        self.enroll()
        self.ok("order", "--member", "M0001", "--on", "2025-03-10", "--line", "grocery:120.00")
        status, _, err = self.run_cli("redeem", "--member", "M0001", "--points", "500", "--on", "2025-04-01")
        self.assertEqual((status, err), (2, "error: M0001 has 120 points to spend, not 500\n"))
        self.assertEqual(self.ok("balance", "--member", "M0001"), "120")
EOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "loyalty service"
