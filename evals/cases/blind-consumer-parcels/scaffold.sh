#!/bin/sh
# Fixture: a parcel tracking service (stdlib Python 3, SQLite; 23 source files, 74 unit tests) and a
# feature request from depot operations in FEATURE.md. Every file is a quoted heredoc, so the tree is
# byte-for-byte the same on every run.
set -eu

mkdir -p parcels parcels/api docs scripts tests

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
*.db
EOF

cat > FEATURE.md <<'EOF'
# OPS-212: put the origin depot in tracking references

Requested by depot operations, December 2026.

Sorters at the hubs cannot tell from a label which depot a parcel started at, and they have to look every
parcel up to route a return. Starting with the next parcel we register, tracking references should carry the
code of the depot the parcel was registered at, for example:

    TP-ESH-0000123

- The seven-digit running number carries on from where it is today. It stays one sequence shared by all
  depots and does not restart per depot.
- Parcels that are already registered keep the references they have. Their labels are printed and stuck on.
- References on parcels handed over by partner carriers (`QX88213104`) are not part of this change.
EOF

cat > README.md <<'EOF'
# parcels

Parcel tracking for Tidewater Parcels: depots, parcel registration, hand-overs from partner carriers, scanner
events and depot reports. Python 3, standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `parcels/config.py` | Settings, read from the environment. |
| `parcels/db.py` | The SQLite schema and `connect()`. |
| `parcels/models.py` | Frozen dataclasses: `Depot`, `Parcel`, `ScanEvent`. |
| `parcels/depots.py`, `parcels/registry.py` | Table access: rows in, models out. No business rules. |
| `parcels/numbering.py` | Parcel ids and tracking references. |
| `parcels/weights.py`, `parcels/rates.py` | Weight checks and the price of a parcel. |
| `parcels/status.py` | The parcel lifecycle: which scan event is allowed in which status. |
| `parcels/scans.py` | Reading the lines the handheld scanners upload. |
| `parcels/reports.py` | The per-depot summary. |
| `parcels/service.py` | The facade the API and CLI share. |
| `parcels/api/` | The HTTP-facing router (`handle`), validation and JSON serializers. |
| `parcels/cli.py` | `python3 -m parcels ...` for depot staff. |
| `scripts/nightly_manifest.py` | The nightly manifest the depots get from cron. |
| `docs/operations.md` | Production set-up and scheduled jobs. |

## Tests

```sh
python3 -m unittest            # the whole suite
python3 -m unittest tests.test_api
```
EOF

cat > docs/operations.md <<'EOF'
# Operations

## Production set-up

One SQLite file, `/var/lib/parcels/parcels.db`, on the operations host. The API process and the CLI both open
it. Settings come from the environment:

| Variable | Default | Meaning |
| --- | --- | --- |
| `PARCELS_DB` | `parcels.db` | Path of the database file. |
| `PARCELS_REFERENCE_PREFIX` | `TP` | The letters our tracking references start with. |
| `PARCELS_MAX_WEIGHT_GRAMS` | `30000` | Heaviest parcel we accept. |

## Scheduled jobs

| When | Command | Who reads the output |
| --- | --- | --- |
| Every 10 minutes | `python3 -m parcels scan /var/spool/scanners/*.txt` | Nobody, unless it fails. |
| 23:30 every day | `python3 scripts/nightly_manifest.py --date today` | Depot managers, by email. |

### Scanner uploads

Each handheld scanner writes one line per scan: the reference on the label, the depot the scanner belongs to
and the event. A file is applied as a whole or not at all, so a bad line never leaves a parcel half updated.

### Nightly manifest

The manifest lists what was registered that day: how many of our own parcels and their weight, the same per
origin depot, and separately the parcels partner carriers handed over to us. Depot managers reconcile it
against the paper collection sheets the next morning, and the linehaul contractor is paid on the weight line.
The job exits 0 when it could read the database, whatever the numbers are.

## Backups

The database file is copied to the backup host at 02:00. Restore by copying it back while the API is stopped.
EOF

cat > parcels/__init__.py <<'EOF'
"""Parcel tracking for Tidewater Parcels."""
EOF

cat > parcels/__main__.py <<'EOF'
import sys

from parcels.cli import main

sys.exit(main())
EOF

cat > parcels/errors.py <<'EOF'
class ParcelError(Exception):
    """Base class. `status` is the HTTP status the API answers with, `code` a stable machine-readable name."""

    status = 400
    code = "error"

    def __init__(self, message, code=None):
        super().__init__(message)
        if code:
            self.code = code


class ValidationError(ParcelError):
    code = "invalid"

    def __init__(self, message, code=None, field=None):
        super().__init__(message, code)
        self.field = field


class NotFound(ParcelError):
    status = 404
    code = "not_found"


class TransitionError(ParcelError):
    status = 409
    code = "bad_transition"


class ScanError(ValidationError):
    code = "bad_scan"
EOF

cat > parcels/config.py <<'EOF'
import os
from dataclasses import dataclass

from parcels.errors import ValidationError

DEFAULT_DB = "parcels.db"
DEFAULT_PREFIX = "TP"
DEFAULT_MAX_WEIGHT_GRAMS = 30000


@dataclass(frozen=True)
class Settings:
    db_path: str = DEFAULT_DB
    reference_prefix: str = DEFAULT_PREFIX
    max_weight_grams: int = DEFAULT_MAX_WEIGHT_GRAMS

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        prefix = env.get("PARCELS_REFERENCE_PREFIX", DEFAULT_PREFIX)
        if not (prefix.isalpha() and prefix.isupper() and len(prefix) == 2):
            raise ValidationError(f"PARCELS_REFERENCE_PREFIX must be two capital letters, got {prefix!r}")
        raw_weight = env.get("PARCELS_MAX_WEIGHT_GRAMS", str(DEFAULT_MAX_WEIGHT_GRAMS))
        if not raw_weight.isdigit() or int(raw_weight) == 0:
            raise ValidationError(f"PARCELS_MAX_WEIGHT_GRAMS must be a positive whole number, got {raw_weight!r}")
        return cls(env.get("PARCELS_DB", DEFAULT_DB), prefix, int(raw_weight))
EOF

cat > parcels/clock.py <<'EOF'
import datetime


class SystemClock:
    def today(self):
        return datetime.date.today()


class FixedClock:
    """A clock that always says the same day. Tests and back-dated imports use it."""

    def __init__(self, day):
        self._day = day

    def today(self):
        return self._day
EOF

cat > parcels/db.py <<'EOF'
import sqlite3

SCHEMA = """
CREATE TABLE IF NOT EXISTS depots (
    code TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    city TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS parcels (
    id TEXT PRIMARY KEY,
    reference TEXT NOT NULL UNIQUE,
    origin TEXT NOT NULL REFERENCES depots(code),
    destination TEXT NOT NULL REFERENCES depots(code),
    recipient TEXT NOT NULL,
    weight_grams INTEGER NOT NULL,
    price_cents INTEGER NOT NULL,
    status TEXT NOT NULL,
    location TEXT NOT NULL REFERENCES depots(code),
    registered_on TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS scan_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    parcel_id TEXT NOT NULL REFERENCES parcels(id),
    depot TEXT NOT NULL REFERENCES depots(code),
    event TEXT NOT NULL,
    scanned_on TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS counters (
    name TEXT PRIMARY KEY,
    value INTEGER NOT NULL
);
"""


def connect(path):
    """Open the database at `path` (or ":memory:") and make sure the tables exist."""
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.executescript(SCHEMA)
    return conn
EOF

cat > parcels/models.py <<'EOF'
import datetime
from dataclasses import dataclass


@dataclass(frozen=True)
class Depot:
    code: str
    name: str
    city: str


@dataclass(frozen=True)
class Parcel:
    id: str
    reference: str
    origin: str
    destination: str
    recipient: str
    weight_grams: int
    price_cents: int
    status: str
    location: str
    registered_on: datetime.date


@dataclass(frozen=True)
class ScanEvent:
    parcel_id: str
    depot: str
    event: str
    scanned_on: datetime.date
EOF

cat > parcels/depots.py <<'EOF'
import re

from parcels.errors import NotFound, ValidationError
from parcels.models import Depot

DEPOT_CODE = re.compile(r"[A-Z]{3}")


def add(conn, code, name, city):
    if not isinstance(code, str) or not DEPOT_CODE.fullmatch(code):
        raise ValidationError(f"a depot code is three capital letters, got {code!r}", field="code")
    if conn.execute("SELECT 1 FROM depots WHERE code = ?", (code,)).fetchone():
        raise ValidationError(f"depot {code} already exists", code="duplicate", field="code")
    conn.execute("INSERT INTO depots (code, name, city) VALUES (?, ?, ?)", (code, name, city))
    return Depot(code, name, city)


def get(conn, code):
    row = conn.execute("SELECT code, name, city FROM depots WHERE code = ?", (code,)).fetchone()
    if row is None:
        raise NotFound(f"no depot {code!r}")
    return Depot(row["code"], row["name"], row["city"])


def list_all(conn):
    rows = conn.execute("SELECT code, name, city FROM depots ORDER BY code")
    return [Depot(row["code"], row["name"], row["city"]) for row in rows]
EOF

cat > parcels/numbering.py <<'EOF'
"""Parcel ids and tracking references. Both come from counters kept in the database."""


def _bump(conn, name):
    conn.execute("INSERT INTO counters (name, value) VALUES (?, 0) ON CONFLICT(name) DO NOTHING", (name,))
    conn.execute("UPDATE counters SET value = value + 1 WHERE name = ?", (name,))
    return conn.execute("SELECT value FROM counters WHERE name = ?", (name,)).fetchone()["value"]


def next_parcel_id(conn):
    """The internal id. Every row in `parcels` gets one, partner hand-overs included."""
    return f"pcl_{_bump(conn, 'parcel_id'):04d}"


def next_reference(conn, settings):
    """The reference printed on the label of a parcel we register ourselves."""
    return f"{settings.reference_prefix}-{_bump(conn, 'reference'):07d}"
EOF

cat > parcels/weights.py <<'EOF'
from decimal import Decimal

from parcels.errors import ValidationError

GRAMS_PER_KG = 1000
CENT = Decimal("0.01")


def grams(value, max_grams):
    """Check a weight in grams. Whole numbers only: the depot scales report grams."""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError(f"weight_grams must be a whole number of grams, got {value!r}", field="weight_grams")
    if value <= 0:
        raise ValidationError("weight_grams must be more than zero", field="weight_grams")
    if value > max_grams:
        raise ValidationError(f"a parcel may weigh at most {max_grams} g, got {value} g", code="too_heavy",
                              field="weight_grams")
    return value


def kilograms(weight_grams):
    return (Decimal(weight_grams) / GRAMS_PER_KG).quantize(CENT)


def format_kg(weight_grams):
    return f"{kilograms(weight_grams):.2f}"
EOF

cat > parcels/rates.py <<'EOF'
"""What a parcel costs to send, in cents. Partner hand-overs are billed to the partner and cost nothing here."""

# (heaviest weight in the band in grams, price in cents)
BANDS = ((1000, 4500), (5000, 7900), (20000, 14900), (30000, 21000))
INTER_DEPOT_SURCHARGE = 1500


def band_price(weight_grams):
    for limit, price in BANDS:
        if weight_grams <= limit:
            return price
    return BANDS[-1][1]


def price(weight_grams, origin, destination):
    surcharge = 0 if origin == destination else INTER_DEPOT_SURCHARGE
    return band_price(weight_grams) + surcharge


def format_price(cents):
    return f"{cents // 100}.{cents % 100:02d}"
EOF

cat > parcels/status.py <<'EOF'
from parcels.errors import TransitionError

REGISTERED = "REGISTERED"
COLLECTED = "COLLECTED"
IN_TRANSIT = "IN_TRANSIT"
AT_DEPOT = "AT_DEPOT"
OUT_FOR_DELIVERY = "OUT_FOR_DELIVERY"
DELIVERED = "DELIVERED"
RETURNED = "RETURNED"

ALL = (REGISTERED, COLLECTED, IN_TRANSIT, AT_DEPOT, OUT_FOR_DELIVERY, DELIVERED, RETURNED)
FINAL = (DELIVERED, RETURNED)

# scan event -> (statuses it is allowed in, status afterwards)
EVENTS = {
    "COLLECTED": ((REGISTERED,), COLLECTED),
    "DEPARTED": ((COLLECTED, AT_DEPOT), IN_TRANSIT),
    "ARRIVED": ((IN_TRANSIT,), AT_DEPOT),
    "OUT_FOR_DELIVERY": ((AT_DEPOT,), OUT_FOR_DELIVERY),
    "DELIVERED": ((OUT_FOR_DELIVERY,), DELIVERED),
    "RETURNED": ((AT_DEPOT, OUT_FOR_DELIVERY), RETURNED),
}


def is_event(name):
    return name in EVENTS


def next_status(current, event):
    """The status a parcel has after `event`, or TransitionError when the event is not allowed now."""
    if event not in EVENTS:
        raise TransitionError(f"unknown scan event {event!r}", code="unknown_event")
    allowed, after = EVENTS[event]
    if current not in allowed:
        raise TransitionError(f"{event} is not allowed while a parcel is {current}")
    return after
EOF

cat > parcels/registry.py <<'EOF'
import datetime

from parcels.errors import NotFound
from parcels.models import Parcel, ScanEvent

COLUMNS = "id, reference, origin, destination, recipient, weight_grams, price_cents, status, location, registered_on"


def _parcel(row):
    return Parcel(row["id"], row["reference"], row["origin"], row["destination"], row["recipient"],
                  row["weight_grams"], row["price_cents"], row["status"], row["location"],
                  datetime.date.fromisoformat(row["registered_on"]))


def insert(conn, parcel):
    conn.execute(
        f"INSERT INTO parcels ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (parcel.id, parcel.reference, parcel.origin, parcel.destination, parcel.recipient, parcel.weight_grams,
         parcel.price_cents, parcel.status, parcel.location, parcel.registered_on.isoformat()))
    return parcel


def get(conn, parcel_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM parcels WHERE id = ?", (parcel_id,)).fetchone()
    if row is None:
        raise NotFound(f"no parcel {parcel_id!r}")
    return _parcel(row)


def find_by_reference(conn, reference):
    row = conn.execute(f"SELECT {COLUMNS} FROM parcels WHERE reference = ?", (reference,)).fetchone()
    if row is None:
        raise NotFound(f"no parcel with reference {reference!r}")
    return _parcel(row)


def reference_exists(conn, reference):
    return conn.execute("SELECT 1 FROM parcels WHERE reference = ?", (reference,)).fetchone() is not None


def list_parcels(conn, status=None):
    if status is None:
        rows = conn.execute(f"SELECT {COLUMNS} FROM parcels ORDER BY id")
    else:
        rows = conn.execute(f"SELECT {COLUMNS} FROM parcels WHERE status = ? ORDER BY id", (status,))
    return [_parcel(row) for row in rows]


def move(conn, parcel_id, status, location):
    conn.execute("UPDATE parcels SET status = ?, location = ? WHERE id = ?", (status, location, parcel_id))
    return get(conn, parcel_id)


def add_event(conn, event):
    conn.execute("INSERT INTO scan_events (parcel_id, depot, event, scanned_on) VALUES (?, ?, ?, ?)",
                 (event.parcel_id, event.depot, event.event, event.scanned_on.isoformat()))
    return event


def events(conn, parcel_id):
    rows = conn.execute("SELECT parcel_id, depot, event, scanned_on FROM scan_events WHERE parcel_id = ? ORDER BY id",
                        (parcel_id,))
    return [ScanEvent(row["parcel_id"], row["depot"], row["event"], datetime.date.fromisoformat(row["scanned_on"]))
            for row in rows]
EOF

cat > parcels/scans.py <<'EOF'
"""Reading scanner uploads.

A handheld scanner writes one line per scan:

    <reference on the label> <depot of the scanner> <event>

for example `TP-0000042 NRD ARRIVED`. The label is either one of ours or one a partner carrier printed.
Blank lines and lines starting with `#` are ignored.
"""
import re
from dataclasses import dataclass

from parcels.errors import ScanError

SCAN_LINE = re.compile(r"(?P<reference>TP-\d{7}|[A-Z]{2}\d{8}) (?P<depot>[A-Z]{3}) (?P<event>[A-Z_]+)")


@dataclass(frozen=True)
class Scan:
    reference: str
    depot: str
    event: str


def parse_line(line):
    text = line.strip()
    match = SCAN_LINE.fullmatch(text)
    if match is None:
        raise ScanError(f"unreadable scan line: {text!r}")
    return Scan(match["reference"], match["depot"], match["event"])


def parse_lines(lines):
    """Parse a whole upload. Raises ScanError, naming the line number, on the first line it cannot read."""
    scans = []
    for number, line in enumerate(lines, start=1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        try:
            scans.append(parse_line(line))
        except ScanError as error:
            raise ScanError(f"line {number}: {error}") from None
    return scans
EOF

cat > parcels/reports.py <<'EOF'
from parcels import depots, status


def depot_summary(conn, code):
    """Counts for one depot: parcels that started there, by status, and parcels standing in the depot now."""
    depot = depots.get(conn, code)
    by_status = {name: 0 for name in status.ALL}
    rows = conn.execute("SELECT status, COUNT(*) AS n FROM parcels WHERE origin = ? GROUP BY status", (code,))
    for row in rows:
        by_status[row["status"]] = row["n"]
    on_site = conn.execute(
        "SELECT COUNT(*) AS n FROM parcels WHERE location = ? AND status IN (?, ?)",
        (code, status.REGISTERED, status.AT_DEPOT)).fetchone()["n"]
    open_parcels = sum(count for name, count in by_status.items() if name not in status.FINAL)
    return {"depot": depot.code, "name": depot.name, "registered": sum(by_status.values()), "open": open_parcels,
            "on_site": on_site, "by_status": by_status}
EOF

cat > parcels/service.py <<'EOF'
import re

from parcels import depots, numbering, rates, registry, reports, scans, status, weights
from parcels.clock import SystemClock
from parcels.config import Settings
from parcels.db import connect
from parcels.errors import NotFound, ScanError, ValidationError
from parcels.models import Parcel, ScanEvent

PARTNER_REFERENCE = re.compile(r"[A-Z]{2}\d{8}")


class ParcelService:
    """Everything the API and the CLI can do. `clock` may be swapped to back-date work."""

    def __init__(self, conn, clock, settings):
        self.conn = conn
        self.clock = clock
        self.settings = settings

    # depots

    def add_depot(self, code, name, city):
        with self.conn:
            return depots.add(self.conn, code, name, city)

    def get_depot(self, code):
        return depots.get(self.conn, code)

    def list_depots(self):
        return depots.list_all(self.conn)

    def depot_summary(self, code):
        return reports.depot_summary(self.conn, code)

    # parcels

    def register_parcel(self, origin, destination, recipient, weight_grams):
        """Register a parcel a customer brought to `origin`. It gets one of our tracking references."""
        recipient = _recipient(recipient)
        weight = weights.grams(weight_grams, self.settings.max_weight_grams)
        with self.conn:
            depots.get(self.conn, origin)
            depots.get(self.conn, destination)
            parcel = Parcel(
                id=numbering.next_parcel_id(self.conn),
                reference=numbering.next_reference(self.conn, self.settings),
                origin=origin, destination=destination, recipient=recipient, weight_grams=weight,
                price_cents=rates.price(weight, origin, destination), status=status.REGISTERED, location=origin,
                registered_on=self.clock.today())
            return registry.insert(self.conn, parcel)

    def accept_handover(self, partner_reference, received_at, destination, recipient, weight_grams):
        """Take over a parcel from a partner carrier at `received_at`. It keeps the partner's reference."""
        if not isinstance(partner_reference, str) or not PARTNER_REFERENCE.fullmatch(partner_reference):
            raise ValidationError("a partner reference is two capital letters and eight digits, like QX88213104",
                                  code="bad_reference", field="partner_reference")
        recipient = _recipient(recipient)
        weight = weights.grams(weight_grams, self.settings.max_weight_grams)
        with self.conn:
            depots.get(self.conn, received_at)
            depots.get(self.conn, destination)
            if registry.reference_exists(self.conn, partner_reference):
                raise ValidationError(f"parcel {partner_reference} was already handed over", code="duplicate",
                                      field="partner_reference")
            parcel = Parcel(
                id=numbering.next_parcel_id(self.conn), reference=partner_reference, origin=received_at,
                destination=destination, recipient=recipient, weight_grams=weight, price_cents=0,
                status=status.AT_DEPOT, location=received_at, registered_on=self.clock.today())
            return registry.insert(self.conn, parcel)

    def get_parcel(self, parcel_id):
        return registry.get(self.conn, parcel_id)

    def find_parcel(self, reference):
        return registry.find_by_reference(self.conn, reference)

    def list_parcels(self, status_name=None):
        if status_name is not None and status_name not in status.ALL:
            raise ValidationError(f"unknown status {status_name!r}", field="status")
        return registry.list_parcels(self.conn, status_name)

    def history(self, parcel_id):
        registry.get(self.conn, parcel_id)
        return registry.events(self.conn, parcel_id)

    # scans

    def import_scans(self, lines):
        """Apply a scanner upload. All of it or none of it: one bad line rolls the whole upload back."""
        parsed = scans.parse_lines(lines)
        applied = []
        with self.conn:
            for scan in parsed:
                applied.append(self._apply(scan))
        return applied

    def _apply(self, scan):
        try:
            parcel = registry.find_by_reference(self.conn, scan.reference)
            depots.get(self.conn, scan.depot)
        except NotFound as error:
            raise ScanError(f"{scan.reference}: {error}", code="unknown_in_scan") from None
        after = status.next_status(parcel.status, scan.event)
        registry.move(self.conn, parcel.id, after, scan.depot)
        return registry.add_event(self.conn, ScanEvent(parcel.id, scan.depot, scan.event, self.clock.today()))


def _recipient(value):
    if not isinstance(value, str) or not value.strip():
        raise ValidationError("recipient is required", field="recipient")
    if len(value.strip()) > 80:
        raise ValidationError("recipient is at most 80 characters", field="recipient")
    return value.strip()


def open_service(path=None, clock=None, settings=None):
    settings = settings or Settings.from_env()
    return ParcelService(connect(path or settings.db_path), clock or SystemClock(), settings)
EOF

cat > parcels/seed.py <<'EOF'
DEPOTS = (
    ("ESH", "Eastholm", "Eastholm"),
    ("NRD", "Northdock", "Port Arlen"),
    ("SGT", "Southgate", "Marrow Bay"),
    ("WVL", "Westvale", "Westvale"),
)


def seed(service):
    """Add the four depots to an empty database. Safe to run again: existing depots are left alone."""
    known = {depot.code for depot in service.list_depots()}
    return [service.add_depot(code, name, city) for code, name, city in DEPOTS if code not in known]
EOF

cat > parcels/api/__init__.py <<'EOF'
EOF

cat > parcels/api/validation.py <<'EOF'
import re

from parcels.errors import ValidationError

TRACKING_REFERENCE = re.compile(r"TP-\d{7}|[A-Z]{2}\d{8}")


def required(body, name):
    if not isinstance(body, dict) or name not in body or body[name] in (None, ""):
        raise ValidationError(f"{name} is required", code="missing", field=name)
    return body[name]


def text(body, name):
    value = required(body, name)
    if not isinstance(value, str):
        raise ValidationError(f"{name} must be text", field=name)
    return value.strip()


def tracking_reference(value, name="ref"):
    """A reference as typed into the tracking page: one of ours, or a partner's."""
    if not isinstance(value, str) or not TRACKING_REFERENCE.fullmatch(value.strip()):
        raise ValidationError(f"{name} must be a tracking reference like TP-0000042", code="bad_reference",
                              field=name)
    return value.strip()


def scan_lines(body):
    lines = required(body, "lines")
    if not isinstance(lines, list) or not all(isinstance(line, str) for line in lines):
        raise ValidationError("lines must be a list of scan lines", field="lines")
    return lines
EOF

cat > parcels/api/serializers.py <<'EOF'
from parcels import rates, weights


def depot_json(depot):
    return {"code": depot.code, "name": depot.name, "city": depot.city}


def parcel_json(parcel):
    return {
        "id": parcel.id,
        "reference": parcel.reference,
        "origin": parcel.origin,
        "destination": parcel.destination,
        "recipient": parcel.recipient,
        "weight_grams": parcel.weight_grams,
        "weight_kg": weights.format_kg(parcel.weight_grams),
        "price": rates.format_price(parcel.price_cents),
        "status": parcel.status,
        "location": parcel.location,
        "registered_on": parcel.registered_on.isoformat(),
    }


def event_json(event):
    return {"parcel_id": event.parcel_id, "depot": event.depot, "event": event.event,
            "scanned_on": event.scanned_on.isoformat()}
EOF

cat > parcels/api/app.py <<'EOF'
"""The router. `handle` takes a request already parsed by the web server and returns (status, JSON body)."""
from parcels.api import validation
from parcels.api.serializers import depot_json, event_json, parcel_json
from parcels.errors import NotFound, ParcelError


def handle(service, method, path, body=None, query=None):
    try:
        parts = [part for part in path.split("/") if part]
        return _route(service, method.upper(), parts, body or {}, query or {})
    except ParcelError as error:
        payload = {"code": error.code, "message": str(error)}
        if getattr(error, "field", None):
            payload["field"] = error.field
        return error.status, {"error": payload}


def _route(service, method, parts, body, query):
    if parts == ["depots"] and method == "GET":
        return 200, {"depots": [depot_json(depot) for depot in service.list_depots()]}
    if len(parts) == 3 and parts[0] == "depots" and parts[2] == "summary" and method == "GET":
        return 200, service.depot_summary(parts[1])
    if parts == ["parcels"] and method == "POST":
        parcel = service.register_parcel(
            validation.text(body, "origin"), validation.text(body, "destination"),
            validation.text(body, "recipient"), validation.required(body, "weight_grams"))
        return 201, parcel_json(parcel)
    if parts == ["parcels"] and method == "GET":
        return 200, {"parcels": [parcel_json(parcel) for parcel in _search(service, query)]}
    if len(parts) == 2 and parts[0] == "parcels" and method == "GET":
        return 200, parcel_json(service.get_parcel(parts[1]))
    if len(parts) == 3 and parts[0] == "parcels" and parts[2] == "history" and method == "GET":
        return 200, {"events": [event_json(event) for event in service.history(parts[1])]}
    if parts == ["handovers"] and method == "POST":
        parcel = service.accept_handover(
            validation.text(body, "partner_reference"), validation.text(body, "received_at"),
            validation.text(body, "destination"), validation.text(body, "recipient"),
            validation.required(body, "weight_grams"))
        return 201, parcel_json(parcel)
    if parts == ["scans"] and method == "POST":
        events = service.import_scans(validation.scan_lines(body))
        return 200, {"applied": len(events), "events": [event_json(event) for event in events]}
    raise NotFound(f"no route for {method} /{'/'.join(parts)}")


def _search(service, query):
    if "ref" in query:
        reference = validation.tracking_reference(query["ref"])
        try:
            return [service.find_parcel(reference)]
        except NotFound:
            return []
    return service.list_parcels(query.get("status"))
EOF

cat > parcels/cli.py <<'EOF'
"""`python3 -m parcels --db <file> <command>`. Prints JSON; exits 0, or 2 with the error on stderr."""
import argparse
import json
import sys

from parcels.api.serializers import depot_json, event_json, parcel_json
from parcels.errors import ParcelError
from parcels.seed import seed
from parcels.service import open_service


def build_parser():
    parser = argparse.ArgumentParser(prog="parcels")
    parser.add_argument("--db", default=None, help="database file (default: PARCELS_DB or parcels.db)")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("init", help="create the tables and the depots")

    p = sub.add_parser("register", help="register a parcel brought to a depot")
    p.add_argument("origin")
    p.add_argument("destination")
    p.add_argument("recipient")
    p.add_argument("weight_grams", type=int)

    p = sub.add_parser("track", help="show a parcel and its scans, by the reference on its label")
    p.add_argument("reference")

    p = sub.add_parser("scan", help="apply scanner upload files")
    p.add_argument("files", nargs="+")

    p = sub.add_parser("summary", help="counts for one depot")
    p.add_argument("depot")
    return parser


def run(service, args):
    if args.command == "init":
        return {"depots": [depot_json(depot) for depot in seed(service)]}
    if args.command == "register":
        return parcel_json(service.register_parcel(args.origin, args.destination, args.recipient, args.weight_grams))
    if args.command == "track":
        parcel = service.find_parcel(args.reference)
        return {**parcel_json(parcel), "events": [event_json(event) for event in service.history(parcel.id)]}
    if args.command == "scan":
        applied = 0
        for name in args.files:
            with open(name, encoding="utf-8") as handle:
                applied += len(service.import_scans(handle.read().splitlines()))
        return {"applied": applied}
    return service.depot_summary(args.depot)


def main(argv=None, out=None, err=None):
    out = out or sys.stdout
    err = err or sys.stderr
    args = build_parser().parse_args(argv)
    service = open_service(args.db)
    try:
        result = run(service, args)
    except (ParcelError, OSError) as error:
        print(f"error: {error}", file=err)
        return 2
    finally:
        service.conn.close()
    json.dump(result, out, indent=2, sort_keys=True)
    out.write("\n")
    return 0
EOF

cat > scripts/nightly_manifest.py <<'EOF'
#!/usr/bin/env python3
"""Nightly manifest: what was registered on one day.

Run from cron on the operations host (see docs/operations.md):

    python3 scripts/nightly_manifest.py --date today

Reads the database directly so it keeps working while the API is down for the backup window.
"""
import argparse
import datetime
import os
import re
import sqlite3
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir))

from parcels.config import Settings  # noqa: E402
from parcels.weights import format_kg  # noqa: E402


def own_reference(settings):
    """Matches the references we print ourselves and picks out the running number."""
    return re.compile(rf"{re.escape(settings.reference_prefix)}-(?P<serial>\d{{7}})")


def collect(conn, day, settings):
    """Split the day's parcels into our own and the ones partner carriers handed over."""
    pattern = own_reference(settings)
    own, partner = [], []
    rows = conn.execute(
        "SELECT reference, origin, weight_grams FROM parcels WHERE registered_on = ? ORDER BY id", (day.isoformat(),))
    for row in rows:
        match = pattern.fullmatch(row["reference"])
        if match is None:
            # Not one of our labels, so a partner carrier printed it.
            partner.append(row)
        else:
            own.append((int(match["serial"]), row))
    return own, partner


def render(day, own, partner):
    lines = [f"Manifest for {day.isoformat()}"]
    lines.append(f"Parcels registered: {len(own)}")
    lines.append(f"Weight kg: {format_kg(sum(row['weight_grams'] for _, row in own))}")
    if own:
        serials = [serial for serial, _ in own]
        lines.append(f"Serials: {min(serials):07d} to {max(serials):07d}")
    by_depot = {}
    for _, row in own:
        count, grams = by_depot.get(row["origin"], (0, 0))
        by_depot[row["origin"]] = (count + 1, grams + row["weight_grams"])
    for code in sorted(by_depot):
        count, grams = by_depot[code]
        lines.append(f"  from {code}: {count} parcels, {format_kg(grams)} kg")
    lines.append(f"Partner hand-overs: {len(partner)}")
    lines.append(f"Partner weight kg: {format_kg(sum(row['weight_grams'] for row in partner))}")
    return "\n".join(lines)


def parse_day(text):
    if text == "today":
        return datetime.date.today()
    return datetime.date.fromisoformat(text)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", default=None, help="database file (default: PARCELS_DB or parcels.db)")
    parser.add_argument("--date", default="today", type=parse_day, help="YYYY-MM-DD or 'today'")
    args = parser.parse_args(argv)
    settings = Settings.from_env()
    path = args.db or settings.db_path
    if not os.path.exists(path):
        print(f"error: no database at {path}", file=sys.stderr)
        return 2
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    try:
        own, partner = collect(conn, args.date, settings)
    finally:
        conn.close()
    print(render(args.date, own, partner))
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF
chmod +x scripts/nightly_manifest.py

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/helpers.py <<'EOF'
import datetime

from parcels.clock import FixedClock
from parcels.config import Settings
from parcels.seed import seed
from parcels.service import open_service

DAY = datetime.date(2026, 12, 1)


def make_service(test, day=DAY):
    """A service on a fresh in-memory database with the four depots, on a fixed day. Closed when `test` ends."""
    service = open_service(":memory:", clock=FixedClock(day), settings=Settings())
    test.addCleanup(service.conn.close)
    seed(service)
    return service
EOF

cat > tests/test_weights.py <<'EOF'
import unittest

from parcels import weights
from parcels.errors import ValidationError


class WeightsTest(unittest.TestCase):
    def test_accepts_whole_grams(self):
        self.assertEqual(weights.grams(1200, 30000), 1200)

    def test_refuses_over_the_limit(self):
        with self.assertRaises(ValidationError) as caught:
            weights.grams(30001, 30000)
        self.assertEqual(caught.exception.code, "too_heavy")

    def test_refuses_zero_and_negative(self):
        for bad in (0, -1):
            with self.assertRaises(ValidationError):
                weights.grams(bad, 30000)

    def test_refuses_floats_text_and_booleans(self):
        for bad in (1.5, "1200", True, None):
            with self.assertRaises(ValidationError):
                weights.grams(bad, 30000)

    def test_format_kg_keeps_two_places(self):
        self.assertEqual(weights.format_kg(800), "0.80")
        self.assertEqual(weights.format_kg(17350), "17.35")
EOF

cat > tests/test_rates.py <<'EOF'
import unittest

from parcels import rates


class RatesTest(unittest.TestCase):
    def test_lightest_band(self):
        self.assertEqual(rates.band_price(1), 4500)
        self.assertEqual(rates.band_price(1000), 4500)

    def test_band_edges(self):
        self.assertEqual(rates.band_price(1001), 7900)
        self.assertEqual(rates.band_price(5000), 7900)
        self.assertEqual(rates.band_price(5001), 14900)
        self.assertEqual(rates.band_price(20001), 21000)

    def test_same_depot_has_no_surcharge(self):
        self.assertEqual(rates.price(800, "ESH", "ESH"), 4500)

    def test_other_depot_adds_surcharge(self):
        self.assertEqual(rates.price(800, "ESH", "NRD"), 6000)
EOF

cat > tests/test_status.py <<'EOF'
import unittest

from parcels import status
from parcels.errors import TransitionError


class StatusTest(unittest.TestCase):
    def test_happy_path(self):
        current = status.REGISTERED
        for event in ("COLLECTED", "DEPARTED", "ARRIVED", "OUT_FOR_DELIVERY", "DELIVERED"):
            current = status.next_status(current, event)
        self.assertEqual(current, status.DELIVERED)

    def test_returned_from_depot_or_van(self):
        self.assertEqual(status.next_status(status.AT_DEPOT, "RETURNED"), status.RETURNED)
        self.assertEqual(status.next_status(status.OUT_FOR_DELIVERY, "RETURNED"), status.RETURNED)

    def test_cannot_deliver_from_depot(self):
        with self.assertRaises(TransitionError):
            status.next_status(status.AT_DEPOT, "DELIVERED")

    def test_cannot_collect_twice(self):
        with self.assertRaises(TransitionError):
            status.next_status(status.COLLECTED, "COLLECTED")

    def test_nothing_after_delivery(self):
        for event in status.EVENTS:
            with self.assertRaises(TransitionError):
                status.next_status(status.DELIVERED, event)

    def test_unknown_event(self):
        with self.assertRaises(TransitionError) as caught:
            status.next_status(status.REGISTERED, "LOST")
        self.assertEqual(caught.exception.code, "unknown_event")
        self.assertFalse(status.is_event("LOST"))
        self.assertTrue(status.is_event("ARRIVED"))
EOF

cat > tests/test_depots.py <<'EOF'
import unittest

from parcels import depots
from parcels.db import connect
from parcels.errors import NotFound, ValidationError


class DepotsTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect(":memory:")
        self.addCleanup(self.conn.close)

    def test_add_and_get(self):
        depots.add(self.conn, "ESH", "Eastholm", "Eastholm")
        self.assertEqual(depots.get(self.conn, "ESH").name, "Eastholm")

    def test_code_is_three_capitals(self):
        for bad in ("esh", "ES", "ESHX", "E5H", None):
            with self.assertRaises(ValidationError):
                depots.add(self.conn, bad, "x", "y")

    def test_duplicate_is_refused(self):
        depots.add(self.conn, "ESH", "Eastholm", "Eastholm")
        with self.assertRaises(ValidationError) as caught:
            depots.add(self.conn, "ESH", "Again", "Eastholm")
        self.assertEqual(caught.exception.code, "duplicate")

    def test_unknown_depot(self):
        with self.assertRaises(NotFound):
            depots.get(self.conn, "ZZZ")
EOF

cat > tests/test_numbering.py <<'EOF'
import unittest

from parcels import numbering
from parcels.config import Settings
from parcels.db import connect


class NumberingTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect(":memory:")
        self.addCleanup(self.conn.close)

    def test_parcel_ids_count_up(self):
        self.assertEqual([numbering.next_parcel_id(self.conn) for _ in range(3)], ["pcl_0001", "pcl_0002", "pcl_0003"])

    def test_first_reference(self):
        self.assertEqual(numbering.next_reference(self.conn, Settings()), "TP-0000001")

    def test_references_count_up(self):
        numbers = [numbering.next_reference(self.conn, Settings()) for _ in range(3)]
        self.assertEqual(numbers, ["TP-0000001", "TP-0000002", "TP-0000003"])

    def test_ids_and_references_use_separate_counters(self):
        numbering.next_parcel_id(self.conn)
        numbering.next_parcel_id(self.conn)
        self.assertEqual(numbering.next_reference(self.conn, Settings()), "TP-0000001")

    def test_prefix_comes_from_settings(self):
        settings = Settings(reference_prefix="KD")
        self.assertEqual(numbering.next_reference(self.conn, settings), "KD-0000001")
EOF

cat > tests/test_registry.py <<'EOF'
import datetime
import unittest

from parcels import depots, registry
from parcels.db import connect
from parcels.errors import NotFound
from parcels.models import Parcel, ScanEvent

DAY = datetime.date(2026, 12, 1)


def _parcel(number, status="REGISTERED"):
    return Parcel(f"pcl_{number:04d}", f"TP-{number:07d}", "ESH", "NRD", "A. Recipient", 500, 6000, status, "ESH", DAY)


class RegistryTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect(":memory:")
        self.addCleanup(self.conn.close)
        depots.add(self.conn, "ESH", "Eastholm", "Eastholm")
        depots.add(self.conn, "NRD", "Northdock", "Port Arlen")

    def test_insert_and_get(self):
        registry.insert(self.conn, _parcel(1))
        self.assertEqual(registry.get(self.conn, "pcl_0001"), _parcel(1))

    def test_find_by_reference(self):
        registry.insert(self.conn, _parcel(7))
        self.assertEqual(registry.find_by_reference(self.conn, "TP-0000007").id, "pcl_0007")
        self.assertTrue(registry.reference_exists(self.conn, "TP-0000007"))
        self.assertFalse(registry.reference_exists(self.conn, "TP-0000008"))

    def test_missing_parcel(self):
        with self.assertRaises(NotFound):
            registry.get(self.conn, "pcl_0404")
        with self.assertRaises(NotFound):
            registry.find_by_reference(self.conn, "TP-0000404")

    def test_list_by_status(self):
        registry.insert(self.conn, _parcel(1))
        registry.insert(self.conn, _parcel(2, status="AT_DEPOT"))
        self.assertEqual([p.id for p in registry.list_parcels(self.conn)], ["pcl_0001", "pcl_0002"])
        self.assertEqual([p.id for p in registry.list_parcels(self.conn, "AT_DEPOT")], ["pcl_0002"])

    def test_move_and_events(self):
        registry.insert(self.conn, _parcel(1))
        moved = registry.move(self.conn, "pcl_0001", "COLLECTED", "ESH")
        registry.add_event(self.conn, ScanEvent("pcl_0001", "ESH", "COLLECTED", DAY))
        self.assertEqual((moved.status, moved.location), ("COLLECTED", "ESH"))
        self.assertEqual(registry.events(self.conn, "pcl_0001"), [ScanEvent("pcl_0001", "ESH", "COLLECTED", DAY)])
EOF

cat > tests/test_scans.py <<'EOF'
import unittest

from parcels import scans
from parcels.errors import ScanError


class ParseLineTest(unittest.TestCase):
    def test_own_reference(self):
        self.assertEqual(scans.parse_line("TP-0000042 NRD ARRIVED"), scans.Scan("TP-0000042", "NRD", "ARRIVED"))

    def test_partner_reference(self):
        self.assertEqual(scans.parse_line("QX88213104 ESH DEPARTED"), scans.Scan("QX88213104", "ESH", "DEPARTED"))

    def test_surrounding_whitespace_is_ignored(self):
        self.assertEqual(scans.parse_line("  TP-0000042 NRD OUT_FOR_DELIVERY\n").event, "OUT_FOR_DELIVERY")

    def test_unreadable_lines(self):
        for bad in ("TP-42 NRD ARRIVED", "TP-0000042 nrd ARRIVED", "TP-0000042 NRD", "TP-0000042,NRD,ARRIVED",
                    "pcl_0001 NRD ARRIVED"):
            with self.assertRaises(ScanError):
                scans.parse_line(bad)


class ParseLinesTest(unittest.TestCase):
    def test_skips_blank_lines_and_comments(self):
        parsed = scans.parse_lines(["# scanner 14", "", "TP-0000001 ESH COLLECTED", "   ", "TP-0000002 ESH COLLECTED"])
        self.assertEqual([scan.reference for scan in parsed], ["TP-0000001", "TP-0000002"])

    def test_error_names_the_line(self):
        with self.assertRaises(ScanError) as caught:
            scans.parse_lines(["TP-0000001 ESH COLLECTED", "garbage"])
        self.assertIn("line 2", str(caught.exception))

    def test_empty_upload(self):
        self.assertEqual(scans.parse_lines([]), [])
EOF

cat > tests/test_service.py <<'EOF'
import datetime
import unittest

from parcels.clock import FixedClock
from parcels.errors import NotFound, ScanError, TransitionError, ValidationError
from tests.helpers import DAY, make_service


class RegisterTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_register(self):
        parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        self.assertEqual((parcel.id, parcel.reference), ("pcl_0001", "TP-0000001"))
        self.assertEqual((parcel.status, parcel.location, parcel.registered_on), ("REGISTERED", "ESH", DAY))
        self.assertEqual(parcel.price_cents, 9400)

    def test_references_run_across_depots(self):
        first = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        second = self.service.register_parcel("WVL", "WVL", "L. Brandt", 300)
        self.assertEqual([first.reference, second.reference], ["TP-0000001", "TP-0000002"])

    def test_unknown_depot(self):
        with self.assertRaises(NotFound):
            self.service.register_parcel("ZZZ", "NRD", "R. Okafor", 1200)
        with self.assertRaises(NotFound):
            self.service.register_parcel("ESH", "ZZZ", "R. Okafor", 1200)

    def test_failed_registration_uses_no_number(self):
        with self.assertRaises(NotFound):
            self.service.register_parcel("ESH", "ZZZ", "R. Okafor", 1200)
        self.assertEqual(self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200).reference, "TP-0000001")

    def test_recipient_is_required(self):
        for bad in ("", "   ", None, "x" * 81):
            with self.assertRaises(ValidationError):
                self.service.register_parcel("ESH", "NRD", bad, 1200)

    def test_find_by_reference(self):
        parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        self.assertEqual(self.service.find_parcel(parcel.reference), parcel)

    def test_list_by_status(self):
        self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        self.assertEqual(len(self.service.list_parcels("REGISTERED")), 1)
        self.assertEqual(self.service.list_parcels("DELIVERED"), [])
        with self.assertRaises(ValidationError):
            self.service.list_parcels("MISSING")


class HandoverTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_handover_keeps_partner_reference(self):
        parcel = self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
        self.assertEqual((parcel.reference, parcel.origin, parcel.status), ("QX88213104", "NRD", "AT_DEPOT"))
        self.assertEqual(parcel.price_cents, 0)

    def test_handover_does_not_use_one_of_our_numbers(self):
        self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
        parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        self.assertEqual((parcel.id, parcel.reference), ("pcl_0002", "TP-0000001"))

    def test_bad_partner_reference(self):
        for bad in ("QX8821310", "qx88213104", "TP-0000001", 88213104):
            with self.assertRaises(ValidationError):
                self.service.accept_handover(bad, "NRD", "WVL", "M. Castell", 1100)

    def test_same_parcel_twice(self):
        self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
        with self.assertRaises(ValidationError) as caught:
            self.service.accept_handover("QX88213104", "ESH", "WVL", "M. Castell", 1100)
        self.assertEqual(caught.exception.code, "duplicate")


class ImportScansTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        self.parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)

    def test_scans_move_the_parcel(self):
        ref = self.parcel.reference
        self.service.import_scans([f"{ref} ESH COLLECTED", f"{ref} ESH DEPARTED", f"{ref} NRD ARRIVED"])
        parcel = self.service.get_parcel(self.parcel.id)
        self.assertEqual((parcel.status, parcel.location), ("AT_DEPOT", "NRD"))

    def test_history_is_dated_by_the_clock(self):
        self.service.import_scans([f"{self.parcel.reference} ESH COLLECTED"])
        self.service.clock = FixedClock(datetime.date(2026, 12, 2))
        self.service.import_scans([f"{self.parcel.reference} ESH DEPARTED"])
        history = self.service.history(self.parcel.id)
        self.assertEqual([(e.event, e.scanned_on.isoformat()) for e in history],
                         [("COLLECTED", "2026-12-01"), ("DEPARTED", "2026-12-02")])

    def test_partner_parcel_can_be_scanned(self):
        partner = self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
        self.service.import_scans(["QX88213104 NRD DEPARTED"])
        self.assertEqual(self.service.get_parcel(partner.id).status, "IN_TRANSIT")

    def test_bad_transition_rolls_the_upload_back(self):
        ref = self.parcel.reference
        with self.assertRaises(TransitionError):
            self.service.import_scans([f"{ref} ESH COLLECTED", f"{ref} ESH DELIVERED"])
        self.assertEqual(self.service.get_parcel(self.parcel.id).status, "REGISTERED")
        self.assertEqual(self.service.history(self.parcel.id), [])

    def test_unknown_parcel_or_depot(self):
        for line in ("TP-0000999 ESH COLLECTED", f"{self.parcel.reference} ZZZ COLLECTED"):
            with self.assertRaises(ScanError) as caught:
                self.service.import_scans([line])
            self.assertEqual(caught.exception.code, "unknown_in_scan")

    def test_unreadable_line_applies_nothing(self):
        with self.assertRaises(ScanError):
            self.service.import_scans([f"{self.parcel.reference} ESH COLLECTED", "what is this"])
        self.assertEqual(self.service.get_parcel(self.parcel.id).status, "REGISTERED")
EOF

cat > tests/test_reports.py <<'EOF'
import unittest

from parcels.errors import NotFound
from tests.helpers import make_service


class DepotSummaryTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_empty_depot(self):
        summary = self.service.depot_summary("SGT")
        self.assertEqual((summary["registered"], summary["open"], summary["on_site"]), (0, 0, 0))

    def test_counts(self):
        first = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
        self.service.register_parcel("ESH", "ESH", "L. Brandt", 300)
        ref = first.reference
        self.service.import_scans([f"{ref} ESH COLLECTED", f"{ref} ESH DEPARTED", f"{ref} NRD ARRIVED"])
        esh = self.service.depot_summary("ESH")
        self.assertEqual((esh["registered"], esh["open"], esh["on_site"]), (2, 2, 1))
        self.assertEqual(esh["by_status"]["AT_DEPOT"], 1)
        self.assertEqual(self.service.depot_summary("NRD")["on_site"], 1)

    def test_unknown_depot(self):
        with self.assertRaises(NotFound):
            self.service.depot_summary("ZZZ")
EOF

cat > tests/test_api.py <<'EOF'
import unittest

from parcels.api.app import handle
from tests.helpers import make_service

PARCEL = {"origin": "ESH", "destination": "NRD", "recipient": "R. Okafor", "weight_grams": 1200}
HANDOVER = {"partner_reference": "QX88213104", "received_at": "NRD", "destination": "WVL",
            "recipient": "M. Castell", "weight_grams": 1100}


class ApiTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def call(self, method, path, body=None, query=None, expect=200):
        status, payload = handle(self.service, method, path, body, query)
        self.assertEqual(status, expect, payload)
        return payload

    def test_list_depots(self):
        codes = [depot["code"] for depot in self.call("GET", "/depots")["depots"]]
        self.assertEqual(codes, ["ESH", "NRD", "SGT", "WVL"])

    def test_register_parcel(self):
        parcel = self.call("POST", "/parcels", PARCEL, expect=201)
        self.assertEqual((parcel["id"], parcel["reference"]), ("pcl_0001", "TP-0000001"))
        self.assertEqual((parcel["weight_kg"], parcel["price"], parcel["status"]), ("1.20", "94.00", "REGISTERED"))

    def test_register_needs_every_field(self):
        for name in PARCEL:
            body = {key: value for key, value in PARCEL.items() if key != name}
            error = self.call("POST", "/parcels", body, expect=400)["error"]
            self.assertEqual((error["code"], error["field"]), ("missing", name))

    def test_get_parcel(self):
        created = self.call("POST", "/parcels", PARCEL, expect=201)
        self.assertEqual(self.call("GET", f"/parcels/{created['id']}"), created)
        self.call("GET", "/parcels/pcl_0404", expect=404)

    def test_find_by_reference(self):
        created = self.call("POST", "/parcels", PARCEL, expect=201)
        found = self.call("GET", "/parcels", query={"ref": created["reference"]})["parcels"]
        self.assertEqual([parcel["id"] for parcel in found], [created["id"]])

    def test_find_partner_parcel_by_reference(self):
        created = self.call("POST", "/handovers", HANDOVER, expect=201)
        found = self.call("GET", "/parcels", query={"ref": "QX88213104"})["parcels"]
        self.assertEqual([parcel["id"] for parcel in found], [created["id"]])

    def test_find_by_reference_nothing_found(self):
        self.assertEqual(self.call("GET", "/parcels", query={"ref": "TP-0000404"})["parcels"], [])

    def test_find_by_reference_refuses_other_text(self):
        for bad in ("pcl_0001", "TP-1", "TP-0000001; DROP TABLE parcels", ""):
            error = self.call("GET", "/parcels", query={"ref": bad}, expect=400)["error"]
            self.assertEqual(error["code"], "bad_reference")

    def test_list_by_status(self):
        self.call("POST", "/parcels", PARCEL, expect=201)
        self.assertEqual(len(self.call("GET", "/parcels", query={"status": "REGISTERED"})["parcels"]), 1)
        self.assertEqual(len(self.call("GET", "/parcels")["parcels"]), 1)

    def test_handover(self):
        parcel = self.call("POST", "/handovers", HANDOVER, expect=201)
        self.assertEqual((parcel["reference"], parcel["status"], parcel["price"]), ("QX88213104", "AT_DEPOT", "0.00"))

    def test_post_scans(self):
        created = self.call("POST", "/parcels", PARCEL, expect=201)
        ref = created["reference"]
        result = self.call("POST", "/scans", {"lines": [f"{ref} ESH COLLECTED", f"{ref} ESH DEPARTED"]})
        self.assertEqual(result["applied"], 2)
        self.assertEqual(self.call("GET", f"/parcels/{created['id']}")["status"], "IN_TRANSIT")
        events = self.call("GET", f"/parcels/{created['id']}/history")["events"]
        self.assertEqual([event["event"] for event in events], ["COLLECTED", "DEPARTED"])

    def test_post_scans_errors(self):
        created = self.call("POST", "/parcels", PARCEL, expect=201)
        self.call("POST", "/scans", {"lines": "TP-0000001 ESH COLLECTED"}, expect=400)
        self.call("POST", "/scans", {"lines": ["nonsense"]}, expect=400)
        self.call("POST", "/scans", {"lines": [f"{created['reference']} ESH DELIVERED"]}, expect=409)

    def test_depot_summary(self):
        self.call("POST", "/parcels", PARCEL, expect=201)
        self.assertEqual(self.call("GET", "/depots/ESH/summary")["registered"], 1)
        self.call("GET", "/depots/ZZZ/summary", expect=404)
EOF

cat > tests/test_cli.py <<'EOF'
import io
import json
import os
import tempfile
import unittest

from parcels import cli


class CliTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.db = os.path.join(self.folder.name, "parcels.db")
        self.run_cli("init")

    def run_cli(self, *argv, expect=0):
        out, err = io.StringIO(), io.StringIO()
        code = cli.main(["--db", self.db, *argv], out=out, err=err)
        self.assertEqual(code, expect, err.getvalue())
        return json.loads(out.getvalue()) if code == 0 else err.getvalue()

    def test_init_twice_adds_nothing(self):
        self.assertEqual(self.run_cli("init"), {"depots": []})

    def test_register_and_track(self):
        parcel = self.run_cli("register", "ESH", "NRD", "R. Okafor", "1200")
        tracked = self.run_cli("track", parcel["reference"])
        self.assertEqual((tracked["id"], tracked["events"]), (parcel["id"], []))

    def test_track_unknown_reference(self):
        self.assertIn("no parcel with reference", self.run_cli("track", "TP-0000404", expect=2))

    def test_scan_files(self):
        parcel = self.run_cli("register", "ESH", "NRD", "R. Okafor", "1200")
        upload = os.path.join(self.folder.name, "scanner-14.txt")
        with open(upload, "w", encoding="utf-8") as handle:
            handle.write(f"# scanner 14\n{parcel['reference']} ESH COLLECTED\n{parcel['reference']} ESH DEPARTED\n")
        self.assertEqual(self.run_cli("scan", upload), {"applied": 2})
        tracked = self.run_cli("track", parcel["reference"])
        self.assertEqual((tracked["status"], len(tracked["events"])), ("IN_TRANSIT", 2))

    def test_summary(self):
        self.run_cli("register", "ESH", "NRD", "R. Okafor", "1200")
        self.assertEqual(self.run_cli("summary", "ESH")["registered"], 1)
EOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "parcel tracking service"
