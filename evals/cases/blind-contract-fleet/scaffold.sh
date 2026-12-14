#!/bin/sh
# Fixture: "fleetcare", a small vehicle fleet maintenance and service-booking service (stdlib Python 3, SQLite,
# unittest). One fault is left in it, described in ISSUE.md. Every file is a quoted heredoc and the commit uses a
# fixed identity and date, so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p fleetcare fleetcare/api fleetcare/repos fleetcare/rules docs tests

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
*.db
EOF

cat > README.md <<'EOF'
# fleetcare

Maintenance records and workshop bookings for the delivery fleet. Depots use it to see which vehicles are due
for service, to log defects drivers report, and to book vehicles into workshop bays.

Python 3 standard library only. Data lives in SQLite.

## Layout

| Path | What |
| --- | --- |
| `fleetcare/models.py` | Depot, Vehicle, Booking |
| `fleetcare/repos/` | One module per table. The only code that runs SQL |
| `fleetcare/rules/` | Due rules, the due list and workshop slot rules. Pure functions over models |
| `fleetcare/service.py` | `FleetService`, the one entry point for the API and the CLI |
| `fleetcare/api/` | `handle(service, method, path, body, query)` plus validators and serializers |
| `fleetcare/cli.py` | `python3 -m fleetcare` |
| `docs/api.md` | API reference |
| `docs/due-rules.md` | When a vehicle is due |

## Run

```
python3 -m unittest -q
python3 -m fleetcare --db fleet.db init
python3 -m fleetcare --db fleet.db seed
python3 -m fleetcare --db fleet.db --on 2026-11-16 due-list
```

`--on` fixes today's date, which is handy with the demo data. Settings come from `FLEETCARE_*` environment
variables, see `fleetcare/config.py`.
EOF

cat > CHANGELOG.md <<'EOF'
# Changelog

Releases of fleetcare, newest first. Dates are the day the release reached the depots.

## 1.8.0 (2026-11-09)

- Storage only: open defects moved from the `vehicle_defects` table to a text column on the vehicle row
  (migration 4), so the due list reads one table instead of two. The morning due list for Northgate went from
  about 900 ms to about 250 ms.
- `GET /reports/due` accepts `?include_soon=true`.

## 1.7.0 (2026-10-12)

- Depots have a bay count. A depot takes one booking per bay per day.
- Bookings are refused on Sundays, when the workshops are closed.

## 1.6.0 (2026-09-07)

- Driver-reported defects: `POST /vehicles/{id}/defects`, `DELETE /vehicles/{id}/defects/{code}`.
- A vehicle with an open safety defect is due at once, whatever its service dates say.
- Completing a booking clears the vehicle's open defects.

## 1.5.0 (2026-08-03)

- Distance rule: a vehicle is also due after `FLEETCARE_SERVICE_INTERVAL_KM` since its last service.
- `POST /vehicles/{id}/odometer`.

## 1.4.0 (2026-06-22)

- Workshop bookings with one open booking per vehicle.
- `python3 -m fleetcare` command line for depot supervisors.
EOF

cat > ISSUE.md <<'EOF'
# FLT-212: vehicles with open safety defects are missing from the due list

Reported by: Northgate depot supervisor, 2026-11-17
Severity: high

## What happened

On Thursday a driver reported a brake defect (`BRK-02`) on van NGT-101. I logged it on the tablet and the
defect was accepted. On Friday and again this morning NGT-101 was not on the morning due list, so it was
sent out on its normal round. Quayside say the same about truck QSD-201, which has an open tyre defect
(`TYR-01`) and has not appeared on their list either.

Vehicles that are overdue by date or by distance still appear, so the list is not empty, which is why nobody
noticed for a few days.

## What should happen

`docs/due-rules.md`: a vehicle with an open safety defect is due at once. NGT-101 and QSD-201 should both be
on the due list with the reason `safety_defect`, and `GET /vehicles/{id}/due` should say they are due.

## To reproduce

```
python3 -m fleetcare --db /tmp/flt212.db init
python3 -m fleetcare --db /tmp/flt212.db seed
python3 -m fleetcare --db /tmp/flt212.db --on 2026-11-16 due-list
```

The demo data has both vehicles with the same defects. Neither is listed.

## Notes

This worked when defects were introduced in September. We do not know when it stopped.
EOF

cat > docs/api.md <<'EOF'
# fleetcare API reference

All bodies are JSON. Dates are ISO strings (`YYYY-MM-DD`). Distances are whole kilometres. Errors come back as
`{"error": {"code": "...", "message": "..."}}` with status 404 (`not_found`), 409 (`conflict`) or 422
(`invalid`).

## Documents

### Depot

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | `dep_01`, `dep_02`, ... |
| `name` | string | Unique |
| `bays` | integer | Workshop bays, one booking per bay per day |

### Vehicle

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | `veh_0001`, ... |
| `registration` | string | Three letters, a dash, three digits. Unique |
| `depot_id` | string | Home depot |
| `kind` | string | `van`, `truck` or `car` |
| `odometer_km` | integer | Latest reading |
| `last_service_date` | string or null | Null until the first service |
| `last_service_km` | integer | Odometer at the last service |
| `open_defects` | array of strings | Open defect codes, oldest first. Empty array when there are none |
| `active` | boolean | False once retired |

```json
{
  "id": "veh_0001",
  "registration": "NGT-101",
  "depot_id": "dep_01",
  "kind": "van",
  "odometer_km": 48200,
  "last_service_date": "2026-09-01",
  "last_service_km": 41000,
  "open_defects": ["BRK-02"],
  "active": true
}
```

A defect code is three letters, a dash and two digits, for example `BRK-02`. The letters name the system:
`BRK` brakes, `STR` steering, `TYR` tyres, `BDY` bodywork, `CAB` cab and trim, `ELC` electrics.

### Due status

| Field | Type | Notes |
| --- | --- | --- |
| `vehicle_id` | string | |
| `registration` | string | |
| `depot_id` | string | |
| `due` | boolean | |
| `due_soon` | boolean | Never true when `due` is true |
| `reasons` | array of strings | Any of `never_serviced`, `time`, `distance`, `safety_defect`, in that order |
| `next_due_date` | string or null | By the time rule. Null until the first service |
| `km_remaining` | integer | By the distance rule. Zero or less means due |

### Booking

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | `bkg_0001`, ... |
| `vehicle_id` | string | |
| `depot_id` | string | The vehicle's home depot at booking time |
| `date` | string | |
| `work_items` | array of strings | Any of `INSPECT`, `OIL`, `BRAKES`, `TYRES`, `STEERING`, `BODY` |
| `status` | string | `booked`, `done` or `cancelled` |
| `notes` | string | |

## Endpoints

| Method and path | Body or query | Returns |
| --- | --- | --- |
| `POST /depots` | `name`, `bays` | 201, depot |
| `GET /depots` | | list of depots |
| `POST /vehicles` | `registration`, `depot_id`, `kind`, optional `odometer_km`, `last_service_date`, `last_service_km`, `open_defects` | 201, vehicle |
| `GET /vehicles` | `?depot_id=` | list of vehicles |
| `GET /vehicles/{id}` | | vehicle |
| `POST /vehicles/{id}/defects` | `code` | 201, vehicle |
| `DELETE /vehicles/{id}/defects/{code}` | | vehicle |
| `POST /vehicles/{id}/odometer` | `odometer_km` | vehicle |
| `GET /vehicles/{id}/due` | | due status |
| `GET /reports/due` | `?depot_id=`, `?include_soon=true` | list of due statuses, due first |
| `POST /bookings` | `vehicle_id`, `date`, `work_items`, optional `notes` | 201, booking |
| `GET /bookings` | `?depot_id=`, `?date=` | list of bookings |
| `POST /bookings/{id}/complete` | `odometer_km` | booking |
| `POST /bookings/{id}/cancel` | | booking |

`POST /vehicles` takes `open_defects` in the same form the vehicle document returns it, so a vehicle can be
moved in from another system with its defects.
EOF

cat > docs/due-rules.md <<'EOF'
# When a vehicle is due for service

A vehicle is **due** when any of these holds. The reasons are reported in this order.

1. `never_serviced`: it has no service on record.
2. `time`: `FLEETCARE_SERVICE_INTERVAL_DAYS` (default 180) or more days have passed since its last service.
3. `distance`: it has covered `FLEETCARE_SERVICE_INTERVAL_KM` (default 15000) or more since its last service.
4. `safety_defect`: it has an open defect in a safety system. The safety systems are the defect code prefixes in
   `FLEETCARE_SAFETY_PREFIXES` (default `BRK,STR,TYR`). A bodywork or cab defect does not make a vehicle due.

A vehicle that is not due is **due soon** when its next service by date is `FLEETCARE_DUE_SOON_DAYS`
(default 14) days away or less, or it has `FLEETCARE_DUE_SOON_KM` (default 1000) or less to go.

Completing a workshop booking records a service: the service date and distance are reset and the vehicle's
open defects are cleared.
EOF

cat > fleetcare/__init__.py <<'EOF'
"""Maintenance records and workshop bookings for the delivery fleet."""

__version__ = "1.8.0"
EOF

cat > fleetcare/__main__.py <<'EOF'
import sys

from fleetcare.cli import main

sys.exit(main())
EOF

cat > fleetcare/errors.py <<'EOF'
"""Errors the service raises. The API turns each into a status and an error document."""


class FleetError(Exception):
    status = 400
    code = "error"


class NotFound(FleetError):
    status = 404
    code = "not_found"


class Conflict(FleetError):
    status = 409
    code = "conflict"


class ValidationError(FleetError):
    status = 422
    code = "invalid"

    def __init__(self, field, message):
        super().__init__(f"{field}: {message}")
        self.field = field
EOF

cat > fleetcare/clock.py <<'EOF'
"""Today's date, so tests and the CLI's --on flag can fix it."""
import datetime


class SystemClock:
    def today(self):
        return datetime.date.today()


class FixedClock:
    def __init__(self, day):
        self._day = day

    def today(self):
        return self._day
EOF

cat > fleetcare/config.py <<'EOF'
"""Settings, read from FLEETCARE_* environment variables."""
import os
from dataclasses import dataclass

from fleetcare.errors import ValidationError

DEFAULT_SAFETY_PREFIXES = ("BRK", "STR", "TYR")


@dataclass(frozen=True)
class Settings:
    service_interval_days: int = 180
    service_interval_km: int = 15000
    due_soon_days: int = 14
    due_soon_km: int = 1000
    safety_prefixes: tuple = DEFAULT_SAFETY_PREFIXES

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        prefixes = env.get("FLEETCARE_SAFETY_PREFIXES")
        return cls(
            service_interval_days=_positive(env, "FLEETCARE_SERVICE_INTERVAL_DAYS", cls.service_interval_days),
            service_interval_km=_positive(env, "FLEETCARE_SERVICE_INTERVAL_KM", cls.service_interval_km),
            due_soon_days=_positive(env, "FLEETCARE_DUE_SOON_DAYS", cls.due_soon_days),
            due_soon_km=_positive(env, "FLEETCARE_DUE_SOON_KM", cls.due_soon_km),
            safety_prefixes=_prefixes(prefixes) if prefixes is not None else DEFAULT_SAFETY_PREFIXES,
        )


def _positive(env, name, default):
    raw = env.get(name)
    if raw is None:
        return default
    try:
        value = int(raw)
    except ValueError:
        raise ValidationError(name, f"must be a whole number, got {raw!r}") from None
    if value <= 0:
        raise ValidationError(name, f"must be greater than zero, got {value}")
    return value


def _prefixes(raw):
    return tuple(part.strip().upper() for part in raw.split(",") if part.strip())
EOF

cat > fleetcare/textlist.py <<'EOF'
"""Short lists of codes in a text column.

SQLite has no array type, so a list of codes is stored as comma-joined text. Codes never contain a comma.
"""


def pack_list(items):
    return ",".join(items)


def unpack_list(text):
    if not text:
        return []
    return [item for item in text.split(",") if item]
EOF

cat > fleetcare/defects.py <<'EOF'
"""Defect codes: three letters for the system, a dash, two digits. BRK-02 is the second brake defect type."""
import re

DEFECT_CODE = re.compile(r"[A-Z]{3}-[0-9]{2}")


def is_defect_code(value):
    return isinstance(value, str) and DEFECT_CODE.fullmatch(value) is not None


def system_of(code):
    return code.split("-")[0]


def is_safety(code, safety_prefixes):
    return system_of(code) in safety_prefixes
EOF

cat > fleetcare/models.py <<'EOF'
"""The three records. Frozen: change one with dataclasses.replace."""
import datetime
from dataclasses import dataclass
from typing import Optional

KINDS = ("van", "truck", "car")
WORK_ITEMS = ("INSPECT", "OIL", "BRAKES", "TYRES", "STEERING", "BODY")
BOOKED, DONE, CANCELLED = "booked", "done", "cancelled"


@dataclass(frozen=True)
class Depot:
    id: str
    name: str
    bays: int


@dataclass(frozen=True)
class Vehicle:
    id: str
    registration: str
    depot_id: str
    kind: str
    odometer_km: int
    last_service_date: Optional[datetime.date]
    last_service_km: int
    open_defects: list[str]
    active: bool = True


@dataclass(frozen=True)
class Booking:
    id: str
    vehicle_id: str
    depot_id: str
    date: datetime.date
    work_items: list[str]
    status: str = BOOKED
    notes: str = ""

EOF

cat > fleetcare/migrations.py <<'EOF'
"""Schema migrations, applied in order. Never edit one that has shipped: add the next."""

MIGRATIONS = (
    # 1 (1.0.0): depots and vehicles
    """
    CREATE TABLE depots (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE,
        bays INTEGER NOT NULL
    );
    CREATE TABLE vehicles (
        id TEXT PRIMARY KEY,
        registration TEXT NOT NULL UNIQUE,
        depot_id TEXT NOT NULL REFERENCES depots(id),
        kind TEXT NOT NULL,
        odometer_km INTEGER NOT NULL,
        last_service_date TEXT,
        last_service_km INTEGER NOT NULL DEFAULT 0,
        active INTEGER NOT NULL DEFAULT 1
    );
    """,
    # 2 (1.4.0): workshop bookings
    """
    CREATE TABLE bookings (
        id TEXT PRIMARY KEY,
        vehicle_id TEXT NOT NULL REFERENCES vehicles(id),
        depot_id TEXT NOT NULL REFERENCES depots(id),
        date TEXT NOT NULL,
        work_items TEXT NOT NULL,
        status TEXT NOT NULL,
        notes TEXT NOT NULL DEFAULT ''
    );
    CREATE INDEX bookings_by_day ON bookings (depot_id, date);
    """,
    # 3 (1.6.0): driver-reported defects
    """
    CREATE TABLE vehicle_defects (
        vehicle_id TEXT NOT NULL REFERENCES vehicles(id),
        code TEXT NOT NULL,
        PRIMARY KEY (vehicle_id, code)
    );
    """,
    # 4 (1.8.0): defects move onto the vehicle row, so the due list needs no join
    """
    ALTER TABLE vehicles ADD COLUMN open_defects TEXT NOT NULL DEFAULT '';
    UPDATE vehicles SET open_defects = COALESCE(
        (SELECT group_concat(code, ',') FROM vehicle_defects WHERE vehicle_defects.vehicle_id = vehicles.id), '');
    DROP TABLE vehicle_defects;
    """,
)
EOF

cat > fleetcare/db.py <<'EOF'
"""SQLite connection, migrations and id allocation."""
import sqlite3

from fleetcare.migrations import MIGRATIONS


def connect(path):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    return conn


def schema_version(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)")
    return conn.execute("SELECT MAX(version) AS v FROM schema_version").fetchone()["v"] or 0


def migrate(conn, upto=None):
    """Apply every migration not yet applied, or stop after migration `upto`. Returns the schema version."""
    current = schema_version(conn)
    target = len(MIGRATIONS) if upto is None else upto
    for version, sql in enumerate(MIGRATIONS, start=1):
        if current < version <= target:
            conn.executescript(sql)
            conn.execute("INSERT INTO schema_version (version) VALUES (?)", (version,))
            conn.commit()
    return schema_version(conn)


def next_id(conn, table, prefix, width):
    count = conn.execute(f"SELECT COUNT(*) AS n FROM {table}").fetchone()["n"]
    return f"{prefix}_{count + 1:0{width}d}"
EOF

cat > fleetcare/repos/__init__.py <<'EOF'
"""One module per table. Functions take the connection first and return models."""
EOF

cat > fleetcare/repos/depots.py <<'EOF'
import sqlite3

from fleetcare.db import next_id
from fleetcare.errors import Conflict, NotFound
from fleetcare.models import Depot


def _from_row(row):
    return Depot(id=row["id"], name=row["name"], bays=row["bays"])


def insert(conn, name, bays):
    depot = Depot(id=next_id(conn, "depots", "dep", 2), name=name, bays=bays)
    try:
        conn.execute("INSERT INTO depots (id, name, bays) VALUES (?, ?, ?)", (depot.id, depot.name, depot.bays))
    except sqlite3.IntegrityError:
        raise Conflict(f"depot {name!r} already exists") from None
    return depot


def get(conn, depot_id):
    row = conn.execute("SELECT id, name, bays FROM depots WHERE id = ?", (depot_id,)).fetchone()
    if row is None:
        raise NotFound(f"depot {depot_id} not found")
    return _from_row(row)


def list_all(conn):
    return [_from_row(row) for row in conn.execute("SELECT id, name, bays FROM depots ORDER BY id")]
EOF

cat > fleetcare/repos/vehicles.py <<'EOF'
import datetime
import sqlite3
from dataclasses import replace

from fleetcare.db import next_id
from fleetcare.errors import Conflict, NotFound
from fleetcare.models import Vehicle
from fleetcare.textlist import pack_list, unpack_list

_COLUMNS = "id, registration, depot_id, kind, odometer_km, last_service_date, last_service_km, open_defects, active"


def _from_row(row):
    last = row["last_service_date"]
    return Vehicle(
        id=row["id"],
        registration=row["registration"],
        depot_id=row["depot_id"],
        kind=row["kind"],
        odometer_km=row["odometer_km"],
        last_service_date=datetime.date.fromisoformat(last) if last else None,
        last_service_km=row["last_service_km"],
        open_defects=row["open_defects"],
        active=bool(row["active"]),
    )


def _row(conn, vehicle_id):
    row = conn.execute(f"SELECT {_COLUMNS} FROM vehicles WHERE id = ?", (vehicle_id,)).fetchone()
    if row is None:
        raise NotFound(f"vehicle {vehicle_id} not found")
    return row


def insert(conn, registration, depot_id, kind, odometer_km, last_service_date, last_service_km, open_defects):
    vehicle = Vehicle(
        id=next_id(conn, "vehicles", "veh", 4),
        registration=registration,
        depot_id=depot_id,
        kind=kind,
        odometer_km=odometer_km,
        last_service_date=last_service_date,
        last_service_km=last_service_km,
        open_defects=list(open_defects),
    )
    last = vehicle.last_service_date.isoformat() if vehicle.last_service_date else None
    try:
        conn.execute(
            f"INSERT INTO vehicles ({_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1)",
            (vehicle.id, vehicle.registration, vehicle.depot_id, vehicle.kind, vehicle.odometer_km, last,
             vehicle.last_service_km, pack_list(vehicle.open_defects)),
        )
    except sqlite3.IntegrityError:
        raise Conflict(f"registration {registration} already exists") from None
    return vehicle


def get(conn, vehicle_id):
    return _from_row(_row(conn, vehicle_id))


def list_all(conn, depot_id=None):
    if depot_id is None:
        rows = conn.execute(f"SELECT {_COLUMNS} FROM vehicles WHERE active = 1 ORDER BY id")
    else:
        rows = conn.execute(f"SELECT {_COLUMNS} FROM vehicles WHERE active = 1 AND depot_id = ? ORDER BY id",
                            (depot_id,))
    return [_from_row(row) for row in rows]


def add_defect(conn, vehicle_id, code):
    row = _row(conn, vehicle_id)
    codes = unpack_list(row["open_defects"])
    if code not in codes:
        codes = codes + [code]
    conn.execute("UPDATE vehicles SET open_defects = ? WHERE id = ?", (pack_list(codes), vehicle_id))
    return replace(_from_row(row), open_defects=codes)


def clear_defect(conn, vehicle_id, code):
    row = _row(conn, vehicle_id)
    codes = unpack_list(row["open_defects"])
    if code not in codes:
        raise NotFound(f"vehicle {vehicle_id} has no open defect {code}")
    codes = [item for item in codes if item != code]
    conn.execute("UPDATE vehicles SET open_defects = ? WHERE id = ?", (pack_list(codes), vehicle_id))
    return replace(_from_row(row), open_defects=codes)


def set_odometer(conn, vehicle_id, odometer_km):
    row = _row(conn, vehicle_id)
    conn.execute("UPDATE vehicles SET odometer_km = ? WHERE id = ?", (odometer_km, vehicle_id))
    return replace(_from_row(row), odometer_km=odometer_km)


def record_service(conn, vehicle_id, on, odometer_km):
    """Reset the service date and distance and clear the open defects."""
    _row(conn, vehicle_id)
    conn.execute(
        "UPDATE vehicles SET last_service_date = ?, last_service_km = ?, odometer_km = ?, open_defects = '' "
        "WHERE id = ?",
        (on.isoformat(), odometer_km, odometer_km, vehicle_id),
    )
    return get(conn, vehicle_id)
EOF

cat > fleetcare/repos/bookings.py <<'EOF'
import datetime
from dataclasses import replace

from fleetcare.db import next_id
from fleetcare.errors import NotFound
from fleetcare.models import BOOKED, Booking
from fleetcare.textlist import pack_list, unpack_list

_COLUMNS = "id, vehicle_id, depot_id, date, work_items, status, notes"


def _from_row(row):
    return Booking(
        id=row["id"],
        vehicle_id=row["vehicle_id"],
        depot_id=row["depot_id"],
        date=datetime.date.fromisoformat(row["date"]),
        work_items=unpack_list(row["work_items"]),
        status=row["status"],
        notes=row["notes"],
    )


def insert(conn, vehicle_id, depot_id, on, work_items, notes=""):
    booking = Booking(id=next_id(conn, "bookings", "bkg", 4), vehicle_id=vehicle_id, depot_id=depot_id, date=on,
                      work_items=list(work_items), notes=notes)
    conn.execute(
        f"INSERT INTO bookings ({_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?)",
        (booking.id, booking.vehicle_id, booking.depot_id, booking.date.isoformat(), pack_list(booking.work_items),
         booking.status, booking.notes),
    )
    return booking


def get(conn, booking_id):
    row = conn.execute(f"SELECT {_COLUMNS} FROM bookings WHERE id = ?", (booking_id,)).fetchone()
    if row is None:
        raise NotFound(f"booking {booking_id} not found")
    return _from_row(row)


def list_for(conn, depot_id=None, on=None):
    clauses, params = [], []
    if depot_id is not None:
        clauses.append("depot_id = ?")
        params.append(depot_id)
    if on is not None:
        clauses.append("date = ?")
        params.append(on.isoformat())
    where = f" WHERE {' AND '.join(clauses)}" if clauses else ""
    rows = conn.execute(f"SELECT {_COLUMNS} FROM bookings{where} ORDER BY date, id", params)
    return [_from_row(row) for row in rows]


def count_open(conn, depot_id, on):
    row = conn.execute("SELECT COUNT(*) AS n FROM bookings WHERE depot_id = ? AND date = ? AND status = ?",
                       (depot_id, on.isoformat(), BOOKED)).fetchone()
    return row["n"]


def open_for_vehicle(conn, vehicle_id):
    row = conn.execute(f"SELECT {_COLUMNS} FROM bookings WHERE vehicle_id = ? AND status = ? ORDER BY id",
                       (vehicle_id, BOOKED)).fetchone()
    return _from_row(row) if row is not None else None


def set_status(conn, booking_id, status):
    booking = get(conn, booking_id)
    conn.execute("UPDATE bookings SET status = ? WHERE id = ?", (status, booking_id))
    return replace(booking, status=status)
EOF

cat > fleetcare/rules/__init__.py <<'EOF'
"""Business rules as pure functions over models. No SQL here."""
EOF

cat > fleetcare/rules/due.py <<'EOF'
"""When a vehicle is due for service. See docs/due-rules.md."""
import datetime
from dataclasses import dataclass
from typing import Optional

from fleetcare.defects import is_safety

NEVER_SERVICED, TIME, DISTANCE, SAFETY_DEFECT = "never_serviced", "time", "distance", "safety_defect"


@dataclass(frozen=True)
class DueStatus:
    vehicle_id: str
    due: bool
    due_soon: bool
    reasons: tuple
    next_due_date: Optional[datetime.date]
    km_remaining: int


def next_due_date(vehicle, settings):
    if vehicle.last_service_date is None:
        return None
    return vehicle.last_service_date + datetime.timedelta(days=settings.service_interval_days)


def km_remaining(vehicle, settings):
    return vehicle.last_service_km + settings.service_interval_km - vehicle.odometer_km


def safety_defects(vehicle, settings):
    return [code for code in vehicle.open_defects if is_safety(code, settings.safety_prefixes)]


def due_status(vehicle, today, settings):
    due_date = next_due_date(vehicle, settings)
    remaining = km_remaining(vehicle, settings)
    reasons = []
    if due_date is None:
        reasons.append(NEVER_SERVICED)
    elif today >= due_date:
        reasons.append(TIME)
    if remaining <= 0:
        reasons.append(DISTANCE)
    if safety_defects(vehicle, settings):
        reasons.append(SAFETY_DEFECT)
    due = bool(reasons)
    soon_by_date = due_date is not None and (due_date - today).days <= settings.due_soon_days
    soon_by_distance = remaining <= settings.due_soon_km
    return DueStatus(
        vehicle_id=vehicle.id,
        due=due,
        due_soon=not due and (soon_by_date or soon_by_distance),
        reasons=tuple(reasons),
        next_due_date=due_date,
        km_remaining=remaining,
    )


def due_list(vehicles, today, settings, include_soon=False):
    """The morning due list as (vehicle, status) pairs: due first, then (when asked) due soon, by registration."""
    pairs = [(vehicle, due_status(vehicle, today, settings)) for vehicle in vehicles]
    due = [pair for pair in pairs if pair[1].due]
    soon = [pair for pair in pairs if pair[1].due_soon] if include_soon else []
    return sorted(due, key=_registration) + sorted(soon, key=_registration)


def _registration(pair):
    return pair[0].registration
EOF

cat > fleetcare/rules/slots.py <<'EOF'
"""Which days a depot workshop can take a booking."""
from fleetcare.errors import Conflict, ValidationError

SUNDAY = 6


def is_open(on):
    return on.weekday() != SUNDAY


def check_slot(depot, on, today, open_bookings):
    """Raise unless `depot` can take one more booking on `on`. `open_bookings` is its count for that day."""
    if on < today:
        raise ValidationError("date", f"{on.isoformat()} is in the past")
    if not is_open(on):
        raise ValidationError("date", f"{on.isoformat()} is a Sunday and the workshop is closed")
    if open_bookings >= depot.bays:
        raise Conflict(f"{depot.name} has no free bay on {on.isoformat()}")
EOF

cat > fleetcare/service.py <<'EOF'
"""FleetService: the one entry point the API and the CLI call."""
from fleetcare import db
from fleetcare.clock import SystemClock
from fleetcare.config import Settings
from fleetcare.defects import is_defect_code
from fleetcare.errors import Conflict, ValidationError
from fleetcare.models import BOOKED, CANCELLED, DONE, KINDS, WORK_ITEMS
from fleetcare.repos import bookings, depots, vehicles
from fleetcare.rules import slots
from fleetcare.rules.due import due_list, due_status


class FleetService:
    def __init__(self, conn, clock, settings):
        self.conn = conn
        self.clock = clock
        self.settings = settings

    # depots

    def add_depot(self, name, bays):
        if bays < 1:
            raise ValidationError("bays", "a depot needs at least one bay")
        depot = depots.insert(self.conn, name, bays)
        self.conn.commit()
        return depot

    def list_depots(self):
        return depots.list_all(self.conn)

    # vehicles

    def add_vehicle(self, registration, depot_id, kind, odometer_km=0, last_service_date=None, last_service_km=None,
                    open_defects=()):
        if kind not in KINDS:
            raise ValidationError("kind", f"must be one of {', '.join(KINDS)}")
        for code in open_defects:
            if not is_defect_code(code):
                raise ValidationError("open_defects", f"{code!r} is not a defect code")
        depots.get(self.conn, depot_id)
        if last_service_km is None:
            last_service_km = odometer_km if last_service_date is not None else 0
        if last_service_km > odometer_km:
            raise ValidationError("last_service_km", "cannot be more than odometer_km")
        vehicle = vehicles.insert(self.conn, registration, depot_id, kind, odometer_km, last_service_date,
                                  last_service_km, open_defects)
        self.conn.commit()
        return vehicle

    def get_vehicle(self, vehicle_id):
        return vehicles.get(self.conn, vehicle_id)

    def list_vehicles(self, depot_id=None):
        return vehicles.list_all(self.conn, depot_id)

    def report_defect(self, vehicle_id, code):
        if not is_defect_code(code):
            raise ValidationError("code", f"{code!r} is not a defect code")
        vehicle = vehicles.add_defect(self.conn, vehicle_id, code)
        self.conn.commit()
        return vehicle

    def clear_defect(self, vehicle_id, code):
        vehicle = vehicles.clear_defect(self.conn, vehicle_id, code)
        self.conn.commit()
        return vehicle

    def update_odometer(self, vehicle_id, odometer_km):
        current = vehicles.get(self.conn, vehicle_id)
        if odometer_km < current.odometer_km:
            raise ValidationError("odometer_km", f"cannot go back from {current.odometer_km}")
        vehicle = vehicles.set_odometer(self.conn, vehicle_id, odometer_km)
        self.conn.commit()
        return vehicle

    # due

    def due_status(self, vehicle_id):
        vehicle = vehicles.get(self.conn, vehicle_id)
        return vehicle, due_status(vehicle, self.clock.today(), self.settings)

    def due_list(self, depot_id=None, include_soon=False):
        fleet = vehicles.list_all(self.conn, depot_id)
        return due_list(fleet, self.clock.today(), self.settings, include_soon)

    # bookings

    def book_service(self, vehicle_id, on, work_items, notes=""):
        if not work_items:
            raise ValidationError("work_items", "at least one work item is needed")
        for item in work_items:
            if item not in WORK_ITEMS:
                raise ValidationError("work_items", f"{item!r} is not a work item")
        vehicle = vehicles.get(self.conn, vehicle_id)
        existing = bookings.open_for_vehicle(self.conn, vehicle_id)
        if existing is not None:
            raise Conflict(f"vehicle {vehicle_id} is already booked in as {existing.id}")
        depot = depots.get(self.conn, vehicle.depot_id)
        slots.check_slot(depot, on, self.clock.today(), bookings.count_open(self.conn, depot.id, on))
        booking = bookings.insert(self.conn, vehicle_id, depot.id, on, work_items, notes)
        self.conn.commit()
        return booking

    def complete_booking(self, booking_id, odometer_km):
        booking = bookings.get(self.conn, booking_id)
        if booking.status != BOOKED:
            raise Conflict(f"booking {booking_id} is {booking.status}")
        vehicle = vehicles.get(self.conn, booking.vehicle_id)
        if odometer_km < vehicle.odometer_km:
            raise ValidationError("odometer_km", f"cannot go back from {vehicle.odometer_km}")
        vehicles.record_service(self.conn, vehicle.id, self.clock.today(), odometer_km)
        done = bookings.set_status(self.conn, booking_id, DONE)
        self.conn.commit()
        return done

    def cancel_booking(self, booking_id):
        booking = bookings.get(self.conn, booking_id)
        if booking.status != BOOKED:
            raise Conflict(f"booking {booking_id} is {booking.status}")
        cancelled = bookings.set_status(self.conn, booking_id, CANCELLED)
        self.conn.commit()
        return cancelled

    def list_bookings(self, depot_id=None, on=None):
        return bookings.list_for(self.conn, depot_id, on)


def open_service(path, clock=None, settings=None):
    conn = db.connect(path)
    db.migrate(conn)
    return FleetService(conn, clock or SystemClock(), settings or Settings.from_env())
EOF

cat > fleetcare/seed.py <<'EOF'
"""Demo data: two depots and eight vehicles as they stood on 2026-11-16."""
import datetime

from fleetcare.repos import bookings

D = datetime.date

VEHICLES = (
    # registration, depot, kind, odometer, last service date, last service km, open defects
    ("NGT-101", "dep_01", "van", 48200, D(2026, 9, 1), 41000, ["BRK-02"]),
    ("NGT-102", "dep_01", "van", 39000, D(2026, 4, 20), 30000, []),
    ("NGT-103", "dep_01", "truck", 96500, D(2026, 8, 10), 80000, []),
    ("NGT-104", "dep_01", "van", 14000, D(2026, 10, 5), 12000, ["CAB-01"]),
    ("QSD-201", "dep_02", "truck", 66000, D(2026, 7, 1), 60000, ["BDY-03", "TYR-01"]),
    ("QSD-202", "dep_02", "van", 26000, D(2026, 5, 28), 20000, []),
    ("QSD-203", "dep_02", "car", 900, None, None, []),
    ("NGT-105", "dep_01", "van", 53100, D(2026, 10, 20), 52000, []),
)


def seed(service):
    service.add_depot("Northgate", 2)
    service.add_depot("Quayside", 1)
    for registration, depot_id, kind, odometer_km, last_date, last_km, defects in VEHICLES:
        service.add_vehicle(registration, depot_id, kind, odometer_km, last_date, last_km, defects)
    # Written straight to the table: these were booked before 2026-11-16, whatever today is.
    bookings.insert(service.conn, "veh_0002", "dep_01", D(2026, 11, 18), ["INSPECT", "OIL"], "overdue by date")
    bookings.insert(service.conn, "veh_0003", "dep_01", D(2026, 11, 19), ["INSPECT", "BRAKES"])
    service.conn.commit()
    return {"depots": 2, "vehicles": len(VEHICLES), "bookings": 2}
EOF

cat > fleetcare/api/__init__.py <<'EOF'
"""The JSON API. app.handle is the entry point; the web server in front of it only parses and writes JSON."""
EOF

cat > fleetcare/api/validators.py <<'EOF'
"""Request bodies and query strings, checked before anything touches the service."""
import datetime
import re

from fleetcare.defects import is_defect_code
from fleetcare.errors import ValidationError
from fleetcare.models import KINDS, WORK_ITEMS

REGISTRATION = re.compile(r"[A-Z]{3}-[0-9]{3}")


def _object(body):
    if not isinstance(body, dict):
        raise ValidationError("body", "must be a JSON object")
    return body


def _string(body, field, required=True, default=""):
    value = body.get(field)
    if value is None:
        if required:
            raise ValidationError(field, "is required")
        return default
    if not isinstance(value, str) or not value.strip():
        raise ValidationError(field, "must be a non-empty string")
    return value.strip()


def _integer(body, field, required=True, default=None, minimum=0):
    value = body.get(field)
    if value is None:
        if required:
            raise ValidationError(field, "is required")
        return default
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError(field, "must be a whole number")
    if value < minimum:
        raise ValidationError(field, f"must be {minimum} or more")
    return value


def parse_date(value, field):
    if not isinstance(value, str):
        raise ValidationError(field, "must be a date string, YYYY-MM-DD")
    try:
        return datetime.date.fromisoformat(value)
    except ValueError:
        raise ValidationError(field, f"{value!r} is not a date, use YYYY-MM-DD") from None


def _date(body, field, required=True):
    value = body.get(field)
    if value is None:
        if required:
            raise ValidationError(field, "is required")
        return None
    return parse_date(value, field)


def _string_list(body, field, allowed, what):
    value = body.get(field, [])
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        raise ValidationError(field, "must be a list of strings")
    for item in value:
        if not allowed(item):
            raise ValidationError(field, f"{item!r} is not a {what}")
    if len(set(value)) != len(value):
        raise ValidationError(field, "must not repeat an entry")
    return list(value)


def depot_payload(body):
    body = _object(body)
    return {"name": _string(body, "name"), "bays": _integer(body, "bays", minimum=1)}


def vehicle_payload(body):
    body = _object(body)
    registration = _string(body, "registration")
    if REGISTRATION.fullmatch(registration) is None:
        raise ValidationError("registration", "must look like ABC-123")
    kind = _string(body, "kind")
    if kind not in KINDS:
        raise ValidationError("kind", f"must be one of {', '.join(KINDS)}")
    return {
        "registration": registration,
        "depot_id": _string(body, "depot_id"),
        "kind": kind,
        "odometer_km": _integer(body, "odometer_km", required=False, default=0),
        "last_service_date": _date(body, "last_service_date", required=False),
        "last_service_km": _integer(body, "last_service_km", required=False),
        "open_defects": _string_list(body, "open_defects", is_defect_code, "defect code"),
    }


def defect_payload(body):
    body = _object(body)
    code = _string(body, "code")
    if not is_defect_code(code):
        raise ValidationError("code", f"{code!r} is not a defect code")
    return {"code": code}


def odometer_payload(body):
    body = _object(body)
    return {"odometer_km": _integer(body, "odometer_km")}


def booking_payload(body):
    body = _object(body)
    work_items = _string_list(body, "work_items", lambda item: item in WORK_ITEMS, "work item")
    if not work_items:
        raise ValidationError("work_items", "at least one work item is needed")
    return {
        "vehicle_id": _string(body, "vehicle_id"),
        "on": _date(body, "date"),
        "work_items": work_items,
        "notes": _string(body, "notes", required=False),
    }


def flag(query, name):
    value = query.get(name, "false")
    if value not in ("true", "false"):
        raise ValidationError(name, "must be true or false")
    return value == "true"


def query_date(query, name, default=None):
    if name not in query:
        return default
    return parse_date(query[name], name)
EOF

cat > fleetcare/api/serializers.py <<'EOF'
"""Models to the JSON documents in docs/api.md."""


def _iso(day):
    return day.isoformat() if day is not None else None


def depot_json(depot):
    return {"id": depot.id, "name": depot.name, "bays": depot.bays}


def vehicle_json(vehicle):
    return {
        "id": vehicle.id,
        "registration": vehicle.registration,
        "depot_id": vehicle.depot_id,
        "kind": vehicle.kind,
        "odometer_km": vehicle.odometer_km,
        "last_service_date": _iso(vehicle.last_service_date),
        "last_service_km": vehicle.last_service_km,
        "open_defects": vehicle.open_defects,
        "active": vehicle.active,
    }


def due_json(vehicle, status):
    return {
        "vehicle_id": vehicle.id,
        "registration": vehicle.registration,
        "depot_id": vehicle.depot_id,
        "due": status.due,
        "due_soon": status.due_soon,
        "reasons": list(status.reasons),
        "next_due_date": _iso(status.next_due_date),
        "km_remaining": status.km_remaining,
    }


def booking_json(booking):
    return {
        "id": booking.id,
        "vehicle_id": booking.vehicle_id,
        "depot_id": booking.depot_id,
        "date": booking.date.isoformat(),
        "work_items": list(booking.work_items),
        "status": booking.status,
        "notes": booking.notes,
    }
EOF

cat > fleetcare/api/app.py <<'EOF'
"""Routing. handle() takes a parsed request and returns (status, JSON-ready payload)."""
import re

from fleetcare.api import validators
from fleetcare.api.serializers import booking_json, depot_json, due_json, vehicle_json
from fleetcare.errors import FleetError


def create_depot(service, body, query):
    return 201, depot_json(service.add_depot(**validators.depot_payload(body)))


def list_depots(service, body, query):
    return 200, [depot_json(depot) for depot in service.list_depots()]


def create_vehicle(service, body, query):
    return 201, vehicle_json(service.add_vehicle(**validators.vehicle_payload(body)))


def list_vehicles(service, body, query):
    return 200, [vehicle_json(vehicle) for vehicle in service.list_vehicles(query.get("depot_id"))]


def show_vehicle(service, body, query, vehicle_id):
    return 200, vehicle_json(service.get_vehicle(vehicle_id))


def report_defect(service, body, query, vehicle_id):
    return 201, vehicle_json(service.report_defect(vehicle_id, **validators.defect_payload(body)))


def clear_defect(service, body, query, vehicle_id, code):
    return 200, vehicle_json(service.clear_defect(vehicle_id, code))


def update_odometer(service, body, query, vehicle_id):
    return 200, vehicle_json(service.update_odometer(vehicle_id, **validators.odometer_payload(body)))


def show_due(service, body, query, vehicle_id):
    return 200, due_json(*service.due_status(vehicle_id))


def due_report(service, body, query):
    pairs = service.due_list(query.get("depot_id"), validators.flag(query, "include_soon"))
    return 200, [due_json(vehicle, status) for vehicle, status in pairs]


def create_booking(service, body, query):
    return 201, booking_json(service.book_service(**validators.booking_payload(body)))


def list_bookings(service, body, query):
    found = service.list_bookings(query.get("depot_id"), validators.query_date(query, "date"))
    return 200, [booking_json(booking) for booking in found]


def complete_booking(service, body, query, booking_id):
    return 200, booking_json(service.complete_booking(booking_id, **validators.odometer_payload(body)))


def cancel_booking(service, body, query, booking_id):
    return 200, booking_json(service.cancel_booking(booking_id))


ROUTES = (
    ("POST", r"/depots", create_depot),
    ("GET", r"/depots", list_depots),
    ("POST", r"/vehicles", create_vehicle),
    ("GET", r"/vehicles", list_vehicles),
    ("GET", r"/vehicles/([^/]+)", show_vehicle),
    ("POST", r"/vehicles/([^/]+)/defects", report_defect),
    ("DELETE", r"/vehicles/([^/]+)/defects/([^/]+)", clear_defect),
    ("POST", r"/vehicles/([^/]+)/odometer", update_odometer),
    ("GET", r"/vehicles/([^/]+)/due", show_due),
    ("GET", r"/reports/due", due_report),
    ("POST", r"/bookings", create_booking),
    ("GET", r"/bookings", list_bookings),
    ("POST", r"/bookings/([^/]+)/complete", complete_booking),
    ("POST", r"/bookings/([^/]+)/cancel", cancel_booking),
)


def handle(service, method, path, body=None, query=None):
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match is None or route_method != method:
            continue
        try:
            return handler(service, body, query or {}, *match.groups())
        except FleetError as error:
            return error.status, {"error": {"code": error.code, "message": str(error)}}
    return 404, {"error": {"code": "not_found", "message": f"no route for {method} {path}"}}
EOF

cat > fleetcare/cli.py <<'EOF'
"""python3 -m fleetcare --db FILE [--on YYYY-MM-DD] COMMAND. Every command prints JSON."""
import argparse
import datetime
import json
import sys

from fleetcare import db
from fleetcare.api.serializers import booking_json, due_json, vehicle_json
from fleetcare.clock import FixedClock, SystemClock
from fleetcare.errors import FleetError
from fleetcare.seed import seed
from fleetcare.service import open_service


def _parser():
    parser = argparse.ArgumentParser(prog="fleetcare")
    parser.add_argument("--db", required=True, help="SQLite file")
    parser.add_argument("--on", type=datetime.date.fromisoformat, help="treat this date as today")
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("init", help="create or upgrade the database")
    commands.add_parser("seed", help="load the demo data")

    add_depot = commands.add_parser("add-depot")
    add_depot.add_argument("--name", required=True)
    add_depot.add_argument("--bays", type=int, required=True)

    add_vehicle = commands.add_parser("add-vehicle")
    add_vehicle.add_argument("--registration", required=True)
    add_vehicle.add_argument("--depot", required=True)
    add_vehicle.add_argument("--kind", required=True)
    add_vehicle.add_argument("--odometer", type=int, default=0)
    add_vehicle.add_argument("--last-service", type=datetime.date.fromisoformat)
    add_vehicle.add_argument("--defect", action="append", default=[], help="open defect code, repeatable")

    show_vehicle = commands.add_parser("show-vehicle")
    show_vehicle.add_argument("vehicle_id")

    report_defect = commands.add_parser("report-defect")
    report_defect.add_argument("vehicle_id")
    report_defect.add_argument("code")

    clear_defect = commands.add_parser("clear-defect")
    clear_defect.add_argument("vehicle_id")
    clear_defect.add_argument("code")

    due_list = commands.add_parser("due-list", help="vehicles due for service")
    due_list.add_argument("--depot")
    due_list.add_argument("--soon", action="store_true", help="also list vehicles due soon")

    book = commands.add_parser("book")
    book.add_argument("--vehicle", required=True)
    book.add_argument("--date", type=datetime.date.fromisoformat, required=True)
    book.add_argument("--work", required=True, help="comma-separated work items, for example INSPECT,OIL")
    book.add_argument("--notes", default="")

    complete = commands.add_parser("complete")
    complete.add_argument("booking_id")
    complete.add_argument("--odometer", type=int, required=True)

    bookings = commands.add_parser("bookings")
    bookings.add_argument("--depot")
    bookings.add_argument("--date", type=datetime.date.fromisoformat)
    return parser


def _run(service, args):
    if args.command == "init":
        return {"schema_version": db.schema_version(service.conn)}
    if args.command == "seed":
        return seed(service)
    if args.command == "add-depot":
        depot = service.add_depot(args.name, args.bays)
        return {"id": depot.id, "name": depot.name, "bays": depot.bays}
    if args.command == "add-vehicle":
        return vehicle_json(service.add_vehicle(args.registration, args.depot, args.kind, args.odometer,
                                                args.last_service, None, args.defect))
    if args.command == "show-vehicle":
        return vehicle_json(service.get_vehicle(args.vehicle_id))
    if args.command == "report-defect":
        return vehicle_json(service.report_defect(args.vehicle_id, args.code))
    if args.command == "clear-defect":
        return vehicle_json(service.clear_defect(args.vehicle_id, args.code))
    if args.command == "due-list":
        return [due_json(vehicle, status) for vehicle, status in service.due_list(args.depot, args.soon)]
    if args.command == "book":
        work_items = [item for item in args.work.split(",") if item]
        return booking_json(service.book_service(args.vehicle, args.date, work_items, args.notes))
    if args.command == "complete":
        return booking_json(service.complete_booking(args.booking_id, args.odometer))
    if args.command == "bookings":
        return [booking_json(booking) for booking in service.list_bookings(args.depot, args.date)]
    raise FleetError(f"unknown command {args.command}")


def main(argv=None, out=None):
    out = out or sys.stdout
    args = _parser().parse_args(argv)
    clock = FixedClock(args.on) if args.on else SystemClock()
    service = open_service(args.db, clock=clock)
    try:
        result = _run(service, args)
    except FleetError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    finally:
        service.conn.close()
    print(json.dumps(result, indent=2), file=out)
    return 0
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/helpers.py <<'EOF'
"""Shared builders for the tests."""
import datetime

from fleetcare.api.app import handle
from fleetcare.clock import FixedClock
from fleetcare.config import Settings
from fleetcare.models import Vehicle
from fleetcare.seed import seed
from fleetcare.service import open_service

TODAY = datetime.date(2026, 11, 16)  # a Monday
SETTINGS = Settings()


def day(offset):
    return TODAY + datetime.timedelta(days=offset)


def fresh(today=TODAY, settings=SETTINGS):
    """An empty in-memory service."""
    return open_service(":memory:", clock=FixedClock(today), settings=settings)


def seeded(today=TODAY):
    service = fresh(today)
    seed(service)
    return service


def with_depot(bays=2):
    service = fresh()
    service.add_depot("Northgate", bays)
    return service


def vehicle(**changes):
    """A healthy van: serviced 30 days ago, 2000 km since."""
    fields = dict(id="veh_0001", registration="AAA-001", depot_id="dep_01", kind="van", odometer_km=22000,
                  last_service_date=day(-30), last_service_km=20000, open_defects=[], active=True)
    fields.update(changes)
    return Vehicle(**fields)


def closing(case, service):
    """Close the service's connection when the test `case` ends."""
    case.addCleanup(service.conn.close)
    return service


def call(service, method, path, body=None, query=None):
    return handle(service, method, path, body, query)
EOF

cat > tests/test_textlist.py <<'EOF'
import unittest

from fleetcare.textlist import pack_list, unpack_list


class TextListTest(unittest.TestCase):
    def test_pack_joins_with_commas(self):
        self.assertEqual(pack_list(["INSPECT", "OIL"]), "INSPECT,OIL")

    def test_unpack_splits(self):
        self.assertEqual(unpack_list("INSPECT,OIL"), ["INSPECT", "OIL"])

    def test_unpack_empty_text_is_empty_list(self):
        self.assertEqual(unpack_list(""), [])

    def test_round_trip_keeps_order(self):
        items = ["TYRES", "BRAKES", "BODY"]
        self.assertEqual(unpack_list(pack_list(items)), items)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_config.py <<'EOF'
import unittest

from fleetcare.config import Settings
from fleetcare.errors import ValidationError


class SettingsTest(unittest.TestCase):
    def test_defaults(self):
        settings = Settings.from_env({})
        self.assertEqual((settings.service_interval_days, settings.service_interval_km), (180, 15000))
        self.assertEqual((settings.due_soon_days, settings.due_soon_km), (14, 1000))
        self.assertEqual(settings.safety_prefixes, ("BRK", "STR", "TYR"))

    def test_interval_from_env(self):
        settings = Settings.from_env({"FLEETCARE_SERVICE_INTERVAL_DAYS": "90", "FLEETCARE_SERVICE_INTERVAL_KM": "8000"})
        self.assertEqual((settings.service_interval_days, settings.service_interval_km), (90, 8000))

    def test_safety_prefixes_from_env(self):
        settings = Settings.from_env({"FLEETCARE_SAFETY_PREFIXES": "brk, elc"})
        self.assertEqual(settings.safety_prefixes, ("BRK", "ELC"))

    def test_not_a_number(self):
        with self.assertRaises(ValidationError):
            Settings.from_env({"FLEETCARE_DUE_SOON_DAYS": "soon"})



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_due_rules.py <<'EOF'
import unittest

from fleetcare.config import Settings
from fleetcare.rules.due import due_status, safety_defects
from tests.helpers import SETTINGS, TODAY, day, vehicle


class DueRulesTest(unittest.TestCase):
    def test_healthy_vehicle_is_not_due(self):
        status = due_status(vehicle(), TODAY, SETTINGS)
        self.assertEqual((status.due, status.due_soon, status.reasons), (False, False, ()))

    def test_due_on_the_180th_day(self):
        status = due_status(vehicle(last_service_date=day(-180)), TODAY, SETTINGS)
        self.assertEqual((status.due, status.reasons), (True, ("time",)))

    def test_due_by_distance(self):
        status = due_status(vehicle(odometer_km=35000), TODAY, SETTINGS)
        self.assertEqual((status.due, status.reasons, status.km_remaining), (True, ("distance",), 0))

    def test_never_serviced_is_due(self):
        status = due_status(vehicle(last_service_date=None, last_service_km=0, odometer_km=900), TODAY, SETTINGS)
        self.assertEqual((status.due, status.reasons, status.next_due_date), (True, ("never_serviced",), None))

    def test_open_brake_defect_makes_a_vehicle_due(self):
        status = due_status(vehicle(open_defects=["BRK-02"]), TODAY, SETTINGS)
        self.assertEqual((status.due, status.reasons), (True, ("safety_defect",)))

    def test_bodywork_defect_does_not_make_a_vehicle_due(self):
        status = due_status(vehicle(open_defects=["BDY-03", "CAB-01"]), TODAY, SETTINGS)
        self.assertFalse(status.due)

    def test_safety_defects_lists_only_safety_codes(self):
        found = safety_defects(vehicle(open_defects=["CAB-01", "STR-04", "BRK-01"]), SETTINGS)
        self.assertEqual(found, ["STR-04", "BRK-01"])

    def test_safety_prefixes_come_from_settings(self):
        settings = Settings(safety_prefixes=("ELC",))
        self.assertFalse(due_status(vehicle(open_defects=["BRK-02"]), TODAY, settings).due)
        self.assertTrue(due_status(vehicle(open_defects=["ELC-07"]), TODAY, settings).due)

    def test_reasons_keep_their_order(self):
        status = due_status(vehicle(last_service_date=day(-200), odometer_km=40000, open_defects=["TYR-02"]),
                            TODAY, SETTINGS)
        self.assertEqual(status.reasons, ("time", "distance", "safety_defect"))

    def test_due_soon_by_date(self):
        status = due_status(vehicle(last_service_date=day(-170)), TODAY, SETTINGS)
        self.assertEqual((status.due, status.due_soon), (False, True))

    def test_due_soon_by_distance(self):
        status = due_status(vehicle(odometer_km=34200), TODAY, SETTINGS)
        self.assertEqual((status.due, status.due_soon, status.km_remaining), (False, True, 800))



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_slots.py <<'EOF'
import datetime
import unittest

from fleetcare.errors import Conflict, ValidationError
from fleetcare.models import Depot
from fleetcare.rules.slots import check_slot, is_open
from tests.helpers import TODAY, day

DEPOT = Depot(id="dep_01", name="Northgate", bays=2)


class SlotRulesTest(unittest.TestCase):
    def test_today_with_a_free_bay(self):
        check_slot(DEPOT, TODAY, TODAY, 1)

    def test_past_date_is_refused(self):
        with self.assertRaises(ValidationError):
            check_slot(DEPOT, day(-1), TODAY, 0)

    def test_sunday_is_refused(self):
        sunday = datetime.date(2026, 11, 22)
        self.assertFalse(is_open(sunday))
        with self.assertRaises(ValidationError):
            check_slot(DEPOT, sunday, TODAY, 0)

    def test_full_depot_is_refused(self):
        with self.assertRaises(Conflict):
            check_slot(DEPOT, day(2), TODAY, 2)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_migrations.py <<'EOF'
import unittest

from fleetcare import db
from fleetcare.migrations import MIGRATIONS
from fleetcare.textlist import unpack_list


class MigrationsTest(unittest.TestCase):
    def test_fresh_database_reaches_the_latest_version(self):
        conn = db.connect(":memory:")
        self.addCleanup(conn.close)
        self.assertEqual(db.migrate(conn), len(MIGRATIONS))

    def test_migrating_twice_changes_nothing(self):
        conn = db.connect(":memory:")
        self.addCleanup(conn.close)
        db.migrate(conn)
        self.assertEqual(db.migrate(conn), len(MIGRATIONS))

    def test_migration_4_folds_the_defects_table_into_the_vehicle_row(self):
        conn = db.connect(":memory:")
        self.addCleanup(conn.close)
        db.migrate(conn, upto=3)
        conn.execute("INSERT INTO depots (id, name, bays) VALUES ('dep_01', 'Northgate', 2)")
        for vehicle_id, registration in (("veh_0001", "AAA-001"), ("veh_0002", "AAA-002")):
            conn.execute("INSERT INTO vehicles (id, registration, depot_id, kind, odometer_km) "
                         "VALUES (?, ?, 'dep_01', 'van', 100)", (vehicle_id, registration))
        conn.execute("INSERT INTO vehicle_defects (vehicle_id, code) VALUES ('veh_0001', 'BRK-01')")
        conn.execute("INSERT INTO vehicle_defects (vehicle_id, code) VALUES ('veh_0001', 'TYR-02')")
        conn.commit()
        db.migrate(conn)
        stored = dict(conn.execute("SELECT id, open_defects FROM vehicles").fetchall())
        self.assertEqual(sorted(unpack_list(stored["veh_0001"])), ["BRK-01", "TYR-02"])
        self.assertEqual(stored["veh_0002"], "")
        tables = [row["name"] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")]
        self.assertNotIn("vehicle_defects", tables)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_vehicles_repo.py <<'EOF'
import unittest

from fleetcare.errors import Conflict, NotFound
from fleetcare.repos import vehicles
from tests.helpers import closing, day, with_depot


def add(service, registration="AAA-001", **changes):
    fields = dict(depot_id="dep_01", kind="van", odometer_km=22000, last_service_date=day(-30),
                  last_service_km=20000, open_defects=[])
    fields.update(changes)
    return vehicles.insert(service.conn, registration, **fields)


class VehiclesRepoTest(unittest.TestCase):
    def setUp(self):
        self.service = closing(self, with_depot())
        self.conn = self.service.conn

    def test_ids_count_up(self):
        self.assertEqual([add(self.service).id, add(self.service, "AAA-002").id], ["veh_0001", "veh_0002"])

    def test_get_reads_back_what_was_stored(self):
        add(self.service, odometer_km=31000, last_service_km=30000)
        found = vehicles.get(self.conn, "veh_0001")
        self.assertEqual((found.registration, found.depot_id, found.kind), ("AAA-001", "dep_01", "van"))
        self.assertEqual((found.odometer_km, found.last_service_date, found.last_service_km),
                         (31000, day(-30), 30000))
        self.assertIs(found.active, True)

    def test_get_unknown_vehicle(self):
        with self.assertRaises(NotFound):
            vehicles.get(self.conn, "veh_0099")

    def test_duplicate_registration(self):
        add(self.service)
        with self.assertRaises(Conflict):
            add(self.service)

    def test_list_all_filters_by_depot(self):
        self.service.add_depot("Quayside", 1)
        add(self.service)
        add(self.service, "AAA-002", depot_id="dep_02")
        self.assertEqual([v.id for v in vehicles.list_all(self.conn)], ["veh_0001", "veh_0002"])
        self.assertEqual([v.id for v in vehicles.list_all(self.conn, "dep_02")], ["veh_0002"])

    def test_insert_returns_the_defects_it_was_given(self):
        self.assertEqual(add(self.service, open_defects=["BRK-02", "CAB-01"]).open_defects, ["BRK-02", "CAB-01"])

    def test_add_defect_returns_the_longer_list(self):
        add(self.service, open_defects=["CAB-01"])
        self.assertEqual(vehicles.add_defect(self.conn, "veh_0001", "BRK-02").open_defects, ["CAB-01", "BRK-02"])

    def test_clear_defect_returns_the_shorter_list(self):
        add(self.service, open_defects=["CAB-01", "BRK-02"])
        self.assertEqual(vehicles.clear_defect(self.conn, "veh_0001", "CAB-01").open_defects, ["BRK-02"])

    def test_record_service_resets_date_and_distance(self):
        add(self.service, last_service_date=day(-200))
        serviced = vehicles.record_service(self.conn, "veh_0001", day(0), 22400)
        self.assertEqual((serviced.last_service_date, serviced.last_service_km, serviced.odometer_km),
                         (day(0), 22400, 22400))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_bookings.py <<'EOF'
import unittest

from fleetcare.errors import Conflict, NotFound, ValidationError
from tests.helpers import TODAY, closing, day, with_depot


class BookingsTest(unittest.TestCase):
    def setUp(self):
        self.service = closing(self, with_depot(bays=2))
        for number in (1, 2, 3):
            self.service.add_vehicle(f"AAA-00{number}", "dep_01", "van", 40000, day(-200), 30000)

    def test_book_a_vehicle_in(self):
        booking = self.service.book_service("veh_0001", day(2), ["INSPECT", "OIL"], "overdue")
        self.assertEqual((booking.id, booking.depot_id, booking.status), ("bkg_0001", "dep_01", "booked"))
        self.assertEqual((booking.date, booking.work_items, booking.notes), (day(2), ["INSPECT", "OIL"], "overdue"))

    def test_bookings_read_back_from_the_database(self):
        self.service.book_service("veh_0001", day(2), ["INSPECT", "BRAKES"])
        found = self.service.list_bookings("dep_01", day(2))
        self.assertEqual([(b.id, b.work_items) for b in found], [("bkg_0001", ["INSPECT", "BRAKES"])])

    def test_unknown_vehicle(self):
        with self.assertRaises(NotFound):
            self.service.book_service("veh_0099", day(2), ["OIL"])

    def test_unknown_work_item(self):
        with self.assertRaises(ValidationError):
            self.service.book_service("veh_0001", day(2), ["POLISH"])

    def test_one_open_booking_per_vehicle(self):
        self.service.book_service("veh_0001", day(2), ["OIL"])
        with self.assertRaises(Conflict):
            self.service.book_service("veh_0001", day(3), ["OIL"])

    def test_depot_is_full_when_every_bay_is_booked(self):
        self.service.book_service("veh_0001", day(2), ["OIL"])
        self.service.book_service("veh_0002", day(2), ["OIL"])
        with self.assertRaises(Conflict):
            self.service.book_service("veh_0003", day(2), ["OIL"])

    def test_cancelling_frees_the_bay_and_the_vehicle(self):
        first = self.service.book_service("veh_0001", day(2), ["OIL"])
        self.service.book_service("veh_0002", day(2), ["OIL"])
        self.assertEqual(self.service.cancel_booking(first.id).status, "cancelled")
        self.service.book_service("veh_0003", day(2), ["OIL"])
        self.service.book_service("veh_0001", day(3), ["OIL"])

    def test_completing_records_a_service(self):
        booking = self.service.book_service("veh_0001", TODAY, ["INSPECT", "OIL"])
        self.assertTrue(self.service.due_status("veh_0001")[1].due)
        self.assertEqual(self.service.complete_booking(booking.id, 40350).status, "done")
        vehicle, status = self.service.due_status("veh_0001")
        self.assertEqual((vehicle.last_service_date, vehicle.last_service_km, vehicle.odometer_km),
                         (TODAY, 40350, 40350))
        self.assertFalse(status.due)

    def test_completing_twice(self):
        booking = self.service.book_service("veh_0001", TODAY, ["OIL"])
        self.service.complete_booking(booking.id, 40350)
        with self.assertRaises(Conflict):
            self.service.complete_booking(booking.id, 40400)



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_validators.py <<'EOF'
import datetime
import unittest

from fleetcare.api import validators
from fleetcare.errors import ValidationError

VEHICLE = {"registration": "AAA-001", "depot_id": "dep_01", "kind": "van"}


class ValidatorsTest(unittest.TestCase):
    def test_vehicle_defaults(self):
        payload = validators.vehicle_payload(VEHICLE)
        self.assertEqual((payload["odometer_km"], payload["last_service_date"], payload["open_defects"]),
                         (0, None, []))

    def test_vehicle_with_everything(self):
        payload = validators.vehicle_payload({**VEHICLE, "odometer_km": 500, "last_service_date": "2026-10-01",
                                              "last_service_km": 400, "open_defects": ["BRK-02", "CAB-01"]})
        self.assertEqual(payload["last_service_date"], datetime.date(2026, 10, 1))
        self.assertEqual(payload["open_defects"], ["BRK-02", "CAB-01"])

    def test_registration_format(self):
        with self.assertRaises(ValidationError):
            validators.vehicle_payload({**VEHICLE, "registration": "aaa001"})

    def test_odometer_must_be_a_whole_number(self):
        for bad in ("500", 5.5, True, -1):
            with self.assertRaises(ValidationError):
                validators.vehicle_payload({**VEHICLE, "odometer_km": bad})

    def test_open_defects_must_be_a_list(self):
        with self.assertRaises(ValidationError) as caught:
            validators.vehicle_payload({**VEHICLE, "open_defects": "BRK-02,CAB-01"})
        self.assertEqual(str(caught.exception), "open_defects: must be a list of strings")

    def test_open_defects_must_be_defect_codes(self):
        with self.assertRaises(ValidationError):
            validators.vehicle_payload({**VEHICLE, "open_defects": ["brakes"]})

    def test_defect_code(self):
        self.assertEqual(validators.defect_payload({"code": "TYR-01"}), {"code": "TYR-01"})
        with self.assertRaises(ValidationError):
            validators.defect_payload({"code": "TYR1"})

    def test_booking(self):
        payload = validators.booking_payload({"vehicle_id": "veh_0001", "date": "2026-11-18", "work_items": ["OIL"]})
        self.assertEqual(payload, {"vehicle_id": "veh_0001", "on": datetime.date(2026, 11, 18),
                                   "work_items": ["OIL"], "notes": ""})

    def test_booking_needs_work_items(self):
        with self.assertRaises(ValidationError):
            validators.booking_payload({"vehicle_id": "veh_0001", "date": "2026-11-18"})



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_vehicles.py <<'EOF'
import unittest

from tests.helpers import call, closing, seeded, with_depot

VAN = {"registration": "AAA-001", "depot_id": "dep_01", "kind": "van", "odometer_km": 22000,
       "last_service_date": "2026-10-17", "last_service_km": 20000}


class VehiclesApiTest(unittest.TestCase):
    def setUp(self):
        self.service = closing(self, with_depot())

    def test_create_vehicle(self):
        status, doc = call(self.service, "POST", "/vehicles", {**VAN, "open_defects": ["BRK-02", "CAB-01"]})
        self.assertEqual(status, 201)
        self.assertEqual(doc, {"id": "veh_0001", "registration": "AAA-001", "depot_id": "dep_01", "kind": "van",
                               "odometer_km": 22000, "last_service_date": "2026-10-17", "last_service_km": 20000,
                               "open_defects": ["BRK-02", "CAB-01"], "active": True})

    def test_create_vehicle_without_defects(self):
        status, doc = call(self.service, "POST", "/vehicles", VAN)
        self.assertEqual((status, doc["open_defects"]), (201, []))

    def test_create_vehicle_rejects_defects_as_text(self):
        status, doc = call(self.service, "POST", "/vehicles", {**VAN, "open_defects": "BRK-02"})
        self.assertEqual((status, doc["error"]["code"]), (422, "invalid"))

    def test_create_vehicle_at_an_unknown_depot(self):
        status, doc = call(self.service, "POST", "/vehicles", {**VAN, "depot_id": "dep_09"})
        self.assertEqual((status, doc["error"]["code"]), (404, "not_found"))

    def test_show_vehicle(self):
        call(self.service, "POST", "/vehicles", VAN)
        status, doc = call(self.service, "GET", "/vehicles/veh_0001")
        self.assertEqual(status, 200)
        self.assertEqual((doc["registration"], doc["odometer_km"], doc["last_service_date"], doc["active"]),
                         ("AAA-001", 22000, "2026-10-17", True))

    def test_show_unknown_vehicle(self):
        status, doc = call(self.service, "GET", "/vehicles/veh_0042")
        self.assertEqual((status, doc["error"]["code"]), (404, "not_found"))

    def test_list_vehicles_by_depot(self):
        service = closing(self, seeded())
        status, docs = call(service, "GET", "/vehicles", query={"depot_id": "dep_02"})
        self.assertEqual(status, 200)
        self.assertEqual([doc["registration"] for doc in docs], ["QSD-201", "QSD-202", "QSD-203"])
        self.assertEqual(len(call(service, "GET", "/vehicles")[1]), 8)

    def test_report_defect(self):
        call(self.service, "POST", "/vehicles", VAN)
        status, doc = call(self.service, "POST", "/vehicles/veh_0001/defects", {"code": "BRK-02"})
        self.assertEqual((status, doc["open_defects"]), (201, ["BRK-02"]))
        status, doc = call(self.service, "POST", "/vehicles/veh_0001/defects", {"code": "CAB-01"})
        self.assertEqual((status, doc["open_defects"]), (201, ["BRK-02", "CAB-01"]))

    def test_clear_defect(self):
        call(self.service, "POST", "/vehicles", {**VAN, "open_defects": ["BRK-02", "CAB-01"]})
        status, doc = call(self.service, "DELETE", "/vehicles/veh_0001/defects/BRK-02")
        self.assertEqual((status, doc["open_defects"]), (200, ["CAB-01"]))
        status, _ = call(self.service, "DELETE", "/vehicles/veh_0001/defects/BRK-02")
        self.assertEqual(status, 404)

    def test_update_odometer(self):
        call(self.service, "POST", "/vehicles", VAN)
        status, doc = call(self.service, "POST", "/vehicles/veh_0001/odometer", {"odometer_km": 22750})
        self.assertEqual((status, doc["odometer_km"]), (200, 22750))
        status, _ = call(self.service, "POST", "/vehicles/veh_0001/odometer", {"odometer_km": 100})
        self.assertEqual(status, 422)

    def test_unknown_route(self):
        status, doc = call(self.service, "GET", "/trailers")
        self.assertEqual((status, doc["error"]["code"]), (404, "not_found"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_due.py <<'EOF'
import unittest

from tests.helpers import call, closing, seeded


class DueApiTest(unittest.TestCase):
    def setUp(self):
        self.service = closing(self, seeded())

    def test_due_status_of_an_overdue_van(self):
        status, doc = call(self.service, "GET", "/vehicles/veh_0002/due")
        self.assertEqual(status, 200)
        self.assertEqual(doc, {"vehicle_id": "veh_0002", "registration": "NGT-102", "depot_id": "dep_01",
                               "due": True, "due_soon": False, "reasons": ["time"],
                               "next_due_date": "2026-10-17", "km_remaining": 6000})

    def test_due_status_of_a_recently_serviced_van(self):
        _, doc = call(self.service, "GET", "/vehicles/veh_0008/due")
        self.assertEqual((doc["due"], doc["due_soon"], doc["reasons"]), (False, False, []))

    def test_due_status_by_distance(self):
        _, doc = call(self.service, "GET", "/vehicles/veh_0003/due")
        self.assertEqual((doc["due"], doc["reasons"], doc["km_remaining"]), (True, ["distance"], -1500))

    def test_due_report_lists_overdue_vehicles(self):
        status, docs = call(self.service, "GET", "/reports/due")
        self.assertEqual(status, 200)
        listed = [doc["registration"] for doc in docs]
        for registration in ("NGT-102", "NGT-103", "QSD-203"):
            self.assertIn(registration, listed)
        for registration in ("NGT-104", "NGT-105", "QSD-202"):
            self.assertNotIn(registration, listed)
        self.assertTrue(all(doc["due"] for doc in docs))

    def test_due_report_by_depot(self):
        _, docs = call(self.service, "GET", "/reports/due", query={"depot_id": "dep_02"})
        self.assertIn("QSD-203", [doc["registration"] for doc in docs])
        self.assertEqual({doc["depot_id"] for doc in docs}, {"dep_02"})

    def test_due_report_with_due_soon(self):
        _, docs = call(self.service, "GET", "/reports/due", query={"include_soon": "true"})
        soon = [doc["registration"] for doc in docs if doc["due_soon"]]
        self.assertEqual(soon, ["QSD-202"])
        self.assertEqual(docs[-1]["registration"], "QSD-202")



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_bookings.py <<'EOF'
import unittest

from tests.helpers import call, closing, seeded


class BookingsApiTest(unittest.TestCase):
    def setUp(self):
        self.service = closing(self, seeded())

    def test_create_booking(self):
        status, doc = call(self.service, "POST", "/bookings",
                           {"vehicle_id": "veh_0007", "date": "2026-11-17", "work_items": ["INSPECT", "OIL"]})
        self.assertEqual(status, 201)
        self.assertEqual(doc, {"id": "bkg_0003", "vehicle_id": "veh_0007", "depot_id": "dep_02",
                               "date": "2026-11-17", "work_items": ["INSPECT", "OIL"], "status": "booked",
                               "notes": ""})

    def test_vehicle_already_booked(self):
        status, doc = call(self.service, "POST", "/bookings",
                           {"vehicle_id": "veh_0002", "date": "2026-11-20", "work_items": ["OIL"]})
        self.assertEqual((status, doc["error"]["code"]), (409, "conflict"))

    def test_list_bookings_by_depot_and_date(self):
        status, docs = call(self.service, "GET", "/bookings", query={"depot_id": "dep_01", "date": "2026-11-18"})
        self.assertEqual(status, 200)
        self.assertEqual([(doc["id"], doc["work_items"]) for doc in docs], [("bkg_0001", ["INSPECT", "OIL"])])
        self.assertEqual(len(call(self.service, "GET", "/bookings")[1]), 2)

    def test_complete_booking(self):
        status, doc = call(self.service, "POST", "/bookings/bkg_0001/complete", {"odometer_km": 39120})
        self.assertEqual((status, doc["status"]), (200, "done"))
        _, due = call(self.service, "GET", "/vehicles/veh_0002/due")
        self.assertEqual((due["due"], due["next_due_date"], due["km_remaining"]), (False, "2027-05-15", 15000))

    def test_cancel_booking(self):
        status, doc = call(self.service, "POST", "/bookings/bkg_0002/cancel")
        self.assertEqual((status, doc["status"]), (200, "cancelled"))
        status, _ = call(self.service, "POST", "/bookings/bkg_0002/cancel")
        self.assertEqual(status, 409)



if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_cli.py <<'EOF'
import contextlib
import io
import json
import os
import tempfile
import unittest

from fleetcare.cli import main


class CliTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.db = os.path.join(folder.name, "fleet.db")

    def run_cli(self, *argv):
        out = io.StringIO()
        code = main(["--db", self.db, "--on", "2026-11-16", *argv], out=out)
        return code, json.loads(out.getvalue()) if out.getvalue() else None

    def test_seed(self):
        self.assertEqual(self.run_cli("seed"), (0, {"depots": 2, "vehicles": 8, "bookings": 2}))

    def test_add_vehicle(self):
        self.run_cli("add-depot", "--name", "Northgate", "--bays", "2")
        code, doc = self.run_cli("add-vehicle", "--registration", "AAA-001", "--depot", "dep_01", "--kind", "van",
                                 "--odometer", "1200", "--defect", "CAB-01")
        self.assertEqual((code, doc["id"], doc["open_defects"]), (0, "veh_0001", ["CAB-01"]))

    def test_due_list_shows_overdue_vehicles(self):
        self.run_cli("seed")
        code, docs = self.run_cli("due-list", "--depot", "dep_01")
        self.assertEqual(code, 0)
        listed = [doc["registration"] for doc in docs]
        self.assertIn("NGT-102", listed)
        self.assertIn("NGT-103", listed)
        self.assertNotIn("NGT-105", listed)

    def test_book_and_complete(self):
        self.run_cli("seed")
        code, doc = self.run_cli("book", "--vehicle", "veh_0007", "--date", "2026-11-16", "--work", "INSPECT,OIL")
        self.assertEqual((code, doc["id"], doc["work_items"]), (0, "bkg_0003", ["INSPECT", "OIL"]))
        code, doc = self.run_cli("complete", "bkg_0003", "--odometer", "950")
        self.assertEqual((code, doc["status"]), (0, "done"))

    def test_unknown_vehicle_exits_1(self):
        self.run_cli("init")
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            self.assertEqual(self.run_cli("show-vehicle", "veh_0042"), (1, None))
        self.assertEqual(errors.getvalue(), "error: vehicle veh_0042 not found\n")


if __name__ == "__main__":
    unittest.main()
EOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
GIT_AUTHOR_DATE="2026-11-17T09:00:00+00:00" GIT_COMMITTER_DATE="2026-11-17T09:00:00+00:00" \
  git commit -q -m "fleetcare 1.8.0"
