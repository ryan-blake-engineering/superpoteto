#!/bin/sh
# Fixture: production records for a small brewery (stdlib Python 3, SQLite; 29 source files,
# 137 unit tests) and a feature request from production planning in FEATURE.md. Every file is a quoted
# heredoc, so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p brewery brewery/api config docs scripts tests

cat > .gitignore <<'EOF'
__pycache__/
*.pyc
*.db
EOF

cat > FEATURE.md <<'EOF'
# BREW-88: batch codes for two brewhouses

Requested by Imogen Farrow (production planning), December 2026.

The second brewhouse, K2, starts brewing this month. Once it does, nobody in packaging or in the taproom can
tell from a batch code which brewhouse a beer came from. Next summer we also expect to brew more than 99
batches in a busy week, and today's two-digit running number cannot hold that.

From the next batch we start, batch codes should look like this:

    26W50-K2-007

That is the two-digit year, `W` and the two-digit brew week, the brewhouse, and a three-digit running number.

- The running number still starts again at 001 each brew week. Both brewhouses share it, so the second batch
  of a week is 002 whichever brewhouse brews it. If a week already has batches when this goes live, the count
  carries on from them.
- Batches we have already started keep the codes they have. Those codes are printed on stock that is already
  out in the trade, so they cannot change.
EOF

cat > README.md <<'EOF'
# brewery

Production records for Marrowfen Brewing: recipes, batches, gravity readings, packaging, kegs, malt deliveries
and the reports built on them. Python 3, standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `brewery/config.py`, `brewery/formats.py` | Settings from the environment, and the file formats in `config/`. |
| `brewery/db.py`, `brewery/models.py` | The SQLite schema, `connect()`, and the frozen dataclasses. |
| `brewery/codes.py` | Batch codes and brew weeks. |
| `brewery/recipes.py`, `brewery/batches.py` | Table access for recipes and batches, and the batch lifecycle. |
| `brewery/gravity.py` | Gravity readings, ABV and attenuation. |
| `brewery/packaging.py`, `brewery/kegs.py` | Packaging runs, and kegs going out and coming back. |
| `brewery/yeast.py` | Yeast generations and re-pitching. |
| `brewery/malt.py` | Malt deliveries and their use-by dates. |
| `brewery/labels.py` | The text printed on a batch's labels. |
| `brewery/recall.py`, `brewery/reports.py`, `brewery/exports.py` | Recalls, production reports, the distributor file. |
| `brewery/service.py` | The facade the API and CLI share. |
| `brewery/api/` | The HTTP-facing router (`handle`), validation and JSON serializers. |
| `brewery/cli.py` | `python3 -m brewery ...` for the brewhouse office. |
| `docs/operations.md` | Production set-up, file exchanges and scheduled jobs. |

## Tests

```sh
python3 -m unittest            # the whole suite
python3 -m unittest tests.test_api
```

Tests run against an in-memory database with a fixed clock (`tests/helpers.py`). Tests that need several
weeks of history load the small season in `tests/helpers.py` instead of brewing it batch by batch.

## Conventions

- Money and volumes are integers (cents, whole litres). ABV is stored in tenths of a percent.
- Dates are ISO strings in the database and `datetime.date` in the code.
- A brew week is the ISO week of the day the batch was brewed.
EOF

cat > brewery/__init__.py <<'EOF'
"""Production records for Marrowfen Brewing."""
EOF

cat > brewery/__main__.py <<'EOF'
import sys

from brewery.cli import main

if __name__ == "__main__":
    sys.exit(main())
EOF

cat > brewery/api/__init__.py <<'EOF'
"""The HTTP-facing layer: `app.handle` takes a request apart and answers with a status and a JSON document."""
EOF

cat > brewery/api/app.py <<'EOF'
"""The router. `handle(service, method, path, body, query)` answers `(status, document)`.

The web server in front of this (not in this repository) decodes JSON bodies and query strings and encodes
the answer.
"""
import re

from brewery.api import serializers, validation
from brewery.errors import BreweryError


def start_batch(service, body, query):
    batch = service.start_batch(validation.text(body, "recipe"), validation.text(body, "brewhouse"),
                                validation.whole_number(body, "volume_litres"))
    return 201, serializers.batch(batch)


def list_batches(service, body, query):
    return 200, {"batches": [serializers.batch(batch) for batch in service.list_batches(query.get("status"))]}


def show_batch(service, body, query, code):
    batch = service.get_batch(validation.batch_code(code))
    return 200, {**serializers.batch(batch), "gravity": service.gravity_summary(batch.code),
                 "packaging": [serializers.run(run) for run in service.packaging_runs(batch.code)]}


def move_batch(service, body, query, code):
    return 200, serializers.batch(service.move_batch(validation.batch_code(code), validation.text(body, "status")))


def batch_label(service, body, query, code):
    return 200, service.label(validation.batch_code(code))


def record_gravity(service, body, query, code):
    return 201, service.record_gravity(validation.batch_code(code), validation.required(body, "gravity"))


def package(service, body, query, code):
    run = service.package(validation.batch_code(code), validation.text(body, "format"),
                          validation.required(body, "litres"))
    return 201, serializers.run(run)


def register_keg(service, body, query):
    return 201, serializers.keg(service.register_keg(validation.text(body, "serial"),
                                                     validation.required(body, "size_litres")))


def show_keg(service, body, query, serial):
    return 200, serializers.keg(service.get_keg(serial))


def ship_keg(service, body, query, serial):
    keg = service.ship_keg(serial, validation.batch_code(validation.required(body, "batch")),
                           validation.text(body, "customer"))
    return 200, serializers.keg(keg)


def keg_returns(service, body, query):
    return 200, service.import_keg_returns(validation.lines(body))


def yeast_status(service, body, query, strain):
    return 200, service.yeast_status(strain)


def malt_delivery(service, body, query):
    delivery = service.record_malt_delivery(validation.required(body, "lot"), validation.text(body, "malt"),
                                            validation.required(body, "kg"))
    return 201, serializers.delivery(delivery)


def malt_lot(service, body, query, lot):
    return 200, service.malt_lot(lot)


def recall(service, body, query):
    found = service.recall(validation.whole_number(query, "year"), validation.whole_number(query, "week"))
    return 200, serializers.recall(found)


def packaged_by_brew_week(service, body, query):
    return 200, {"weeks": service.packaged_by_brew_week()}


def production_report(service, body, query):
    return 200, service.production_report()


def distributor_export(service, body, query):
    return 200, {"lines": service.distributor_export(validation.day(query, "date"))}


ROUTES = (
    ("POST", r"/batches", start_batch),
    ("GET", r"/batches", list_batches),
    ("GET", r"/batches/([^/]+)", show_batch),
    ("POST", r"/batches/([^/]+)/status", move_batch),
    ("GET", r"/batches/([^/]+)/label", batch_label),
    ("POST", r"/batches/([^/]+)/gravity", record_gravity),
    ("POST", r"/batches/([^/]+)/packaging", package),
    ("POST", r"/kegs", register_keg),
    ("POST", r"/kegs/returns", keg_returns),
    ("GET", r"/kegs/([^/]+)", show_keg),
    ("POST", r"/kegs/([^/]+)/ship", ship_keg),
    ("GET", r"/yeast/([^/]+)", yeast_status),
    ("POST", r"/malt/deliveries", malt_delivery),
    ("GET", r"/malt/lots/([^/]+)", malt_lot),
    ("GET", r"/recall", recall),
    ("GET", r"/reports/packaged-by-brew-week", packaged_by_brew_week),
    ("GET", r"/reports/production", production_report),
    ("GET", r"/exports/distributor", distributor_export),
)


def handle(service, method, path, body=None, query=None):
    known_path = False
    for verb, pattern, view in ROUTES:
        match = re.fullmatch(pattern, path)
        if match is None:
            continue
        known_path = True
        if verb != method:
            continue
        try:
            return view(service, body or {}, query or {}, *match.groups())
        except BreweryError as error:
            return error.status, {"error": {"code": error.code, "message": error.message, "field": error.field}}
    if known_path:
        return 405, {"error": {"code": "method_not_allowed", "message": f"{method} is not allowed on {path}",
                               "field": None}}
    return 404, {"error": {"code": "no_route", "message": f"nothing at {path}", "field": None}}
EOF

cat > brewery/api/serializers.py <<'EOF'
"""Models to the JSON documents the API answers with."""


def batch(model):
    return {
        "id": model.id,
        "code": model.code,
        "recipe": model.recipe_id,
        "brewhouse": model.brewhouse,
        "brewed_on": model.brewed_on.isoformat(),
        "volume_litres": model.volume_litres,
        "yeast_generation": model.yeast_generation,
        "status": model.status,
    }


def run(model):
    return {"id": model.id, "batch": model.batch_code, "format": model.format, "litres": model.litres,
            "packaged_on": model.packaged_on.isoformat()}


def keg(model):
    return {"serial": model.serial, "size_litres": model.size_litres, "status": model.status,
            "batch": model.batch_code, "customer": model.customer,
            "returned_on": model.returned_on.isoformat() if model.returned_on else None}


def delivery(model):
    return {"id": model.id, "lot": model.lot, "malt": model.malt, "kg": model.kg,
            "received_on": model.received_on.isoformat()}


def recall(found):
    return {"batches": [batch(model) for model in found["batches"]], "litres_packaged": found["litres_packaged"],
            "kegs": [keg(model) for model in found["kegs"]]}
EOF

cat > brewery/api/validation.py <<'EOF'
"""Checks on what arrives over HTTP, before the service sees it."""
import datetime
import re

from brewery.errors import ValidationError

BATCH_CODE = re.compile(r"B\d{2}(?:0[1-9]|[1-4]\d|5[0-3])\d{2}")


def required(body, name):
    if name not in body or body[name] is None:
        raise ValidationError(f"{name} is required", code="missing", field=name)
    return body[name]


def text(body, name):
    value = required(body, name)
    if not isinstance(value, str) or not value.strip():
        raise ValidationError(f"{name} must be text", field=name)
    return value.strip()


def whole_number(source, name):
    """A whole number from a JSON body (already a number) or from a query string (still text)."""
    value = required(source, name)
    if isinstance(value, str) and re.fullmatch(r"\d{1,6}", value):
        return int(value)
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationError(f"{name} must be a whole number", field=name)
    return value


def batch_code(value, name="batch"):
    if not isinstance(value, str) or not BATCH_CODE.fullmatch(value.strip()):
        raise ValidationError(f"{name} must be a batch code", code="bad_batch_code", field=name)
    return value.strip()


def day(source, name):
    value = source.get(name)
    if value is None:
        return None
    try:
        return datetime.date.fromisoformat(value)
    except (TypeError, ValueError):
        raise ValidationError(f"{name} must be a date like 2026-12-01", field=name) from None


def lines(body, name="lines"):
    value = required(body, name)
    if not isinstance(value, list) or not all(isinstance(line, str) for line in value):
        raise ValidationError(f"{name} must be a list of text lines", field=name)
    return value
EOF

cat > brewery/batches.py <<'EOF'
"""Table access for batches, and the batch lifecycle."""
import datetime

from brewery.errors import Conflict, NotFound, ValidationError
from brewery.models import Batch

FERMENTING = "FERMENTING"
CONDITIONING = "CONDITIONING"
PACKAGED = "PACKAGED"
DUMPED = "DUMPED"

NEXT = {
    FERMENTING: (CONDITIONING, DUMPED),
    CONDITIONING: (PACKAGED, DUMPED),
    PACKAGED: (),
    DUMPED: (),
}


def from_row(row):
    return Batch(row["id"], row["code"], row["recipe_id"], row["brewhouse"],
                 datetime.date.fromisoformat(row["brewed_on"]), row["volume_litres"], row["yeast_generation"],
                 row["status"])


def insert(conn, code, recipe_id, brewhouse, brewed_on, volume_litres, yeast_generation, status=FERMENTING):
    cursor = conn.execute(
        "INSERT INTO batches (code, recipe_id, brewhouse, brewed_on, volume_litres, yeast_generation, status) "
        "VALUES (?, ?, ?, ?, ?, ?, ?)",
        (code, recipe_id, brewhouse, brewed_on.isoformat(), volume_litres, yeast_generation, status))
    return Batch(cursor.lastrowid, code, recipe_id, brewhouse, brewed_on, volume_litres, yeast_generation, status)


def by_code(conn, code):
    row = conn.execute("SELECT * FROM batches WHERE code = ?", (code,)).fetchone()
    if row is None:
        raise NotFound(f"no batch {code}", field="batch")
    return from_row(row)


def list_all(conn, status=None):
    if status is None:
        rows = conn.execute("SELECT * FROM batches ORDER BY id")
    else:
        rows = conn.execute("SELECT * FROM batches WHERE status = ? ORDER BY id", (status,))
    return [from_row(row) for row in rows]


def move(conn, batch, status):
    """Move a batch on in its lifecycle and return the batch as it is now."""
    if status not in NEXT:
        raise ValidationError(f"unknown status {status!r}", field="status")
    if status not in NEXT[batch.status]:
        raise Conflict(f"batch {batch.code} is {batch.status} and cannot become {status}")
    conn.execute("UPDATE batches SET status = ? WHERE id = ?", (status, batch.id))
    return by_code(conn, batch.code)
EOF

cat > brewery/cli.py <<'EOF'
"""`python3 -m brewery ...` for the brewhouse office. Every command prints JSON."""
import argparse
import datetime
import json
import sys

from brewery.api import serializers
from brewery.clock import FixedClock, SystemClock
from brewery.errors import BreweryError
from brewery.seed import seed
from brewery.service import open_service


def _init(service, args):
    return seed(service)


def _brew(service, args):
    return serializers.batch(service.start_batch(args.recipe, args.brewhouse, args.litres))


def _show(service, args):
    batch = service.get_batch(args.code)
    return {**serializers.batch(batch), "gravity": service.gravity_summary(batch.code)}


def _label(service, args):
    return service.label(args.code)


def _package(service, args):
    return serializers.run(service.package(args.code, args.format, args.litres))


def _returns(service, args):
    with open(args.file, encoding="utf-8") as handle:
        return service.import_keg_returns(handle.read().splitlines())


def _recall(service, args):
    return serializers.recall(service.recall(args.year, args.week))


def _report(service, args):
    return {**service.production_report(), "packaged_by_brew_week": service.packaged_by_brew_week()}


def _export(service, args):
    return {"lines": service.distributor_export()}


def build_parser():
    parser = argparse.ArgumentParser(prog="brewery")
    parser.add_argument("--db", help="database file (default: $BREWERY_DB)")
    parser.add_argument("--date", type=datetime.date.fromisoformat, help="enter this as if it were that day")
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("init", help="create the tables and the starting recipes and kegs").set_defaults(run=_init)

    brew = commands.add_parser("brew", help="start a batch")
    brew.add_argument("recipe")
    brew.add_argument("brewhouse")
    brew.add_argument("litres", type=int)
    brew.set_defaults(run=_brew)

    for name, run, text in (("show", _show, "show a batch"), ("label", _label, "print a batch's label text")):
        command = commands.add_parser(name, help=text)
        command.add_argument("code")
        command.set_defaults(run=run)

    package = commands.add_parser("package", help="record a packaging run")
    package.add_argument("code")
    package.add_argument("format")
    package.add_argument("litres", type=int)
    package.set_defaults(run=_package)

    returns = commands.add_parser("returns", help="load a dock scanner file of returned kegs")
    returns.add_argument("file")
    returns.set_defaults(run=_returns)

    recall = commands.add_parser("recall", help="list what a brew week touched")
    recall.add_argument("year", type=int)
    recall.add_argument("week", type=int)
    recall.set_defaults(run=_recall)

    commands.add_parser("report", help="the production report").set_defaults(run=_report)
    commands.add_parser("export", help="the distributor stock file for the day").set_defaults(run=_export)
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    service = open_service(args.db, clock=FixedClock(args.date) if args.date else SystemClock())
    try:
        result = args.run(service, args)
    except BreweryError as error:
        print(f"error: {error.message}", file=sys.stderr)
        return 2
    finally:
        service.conn.close()
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0
EOF

cat > brewery/clock.py <<'EOF'
import datetime


class SystemClock:
    def today(self):
        return datetime.date.today()


class FixedClock:
    """A clock that always shows the same day: for tests and for back-dated entries."""

    def __init__(self, today):
        self._today = today

    def today(self):
        return self._today
EOF

cat > brewery/codes.py <<'EOF'
"""Batch codes.

A batch gets its code when it is started: `B`, the two-digit year and week it was brewed in, and a two-digit
running number that starts again at 01 each brew week.
"""
import datetime
import re
from dataclasses import dataclass

from brewery.errors import Conflict, ValidationError

CODE = re.compile(r"B(?P<year>\d{2})(?P<week>\d{2})(?P<number>\d{2})")
MAX_NUMBER = 99


@dataclass(frozen=True)
class BatchCode:
    year: int
    week: int
    number: int


def brew_week(day):
    """The ISO year and week a day falls in. Late December can belong to week 1 of the next year."""
    iso = day.isocalendar()
    return iso[0], iso[1]


def week_label(year, week):
    return f"{year}-W{week:02d}"


def format_code(year, week, number):
    return f"B{year % 100:02d}{week:02d}{number:02d}"


def parse_code(code):
    match = CODE.fullmatch(code) if isinstance(code, str) else None
    if match is None:
        raise ValidationError(f"{code!r} is not a batch code", code="bad_batch_code")
    parsed = BatchCode(2000 + int(match["year"]), int(match["week"]), int(match["number"]))
    try:
        datetime.date.fromisocalendar(parsed.year, parsed.week, 1)
    except ValueError:
        raise ValidationError(f"{code!r} is not a batch code: no week {parsed.week}", code="bad_batch_code") from None
    return parsed


def next_code(conn, day):
    """The code for a batch brewed on `day`. Call inside the transaction that inserts the batch."""
    year, week = brew_week(day)
    name = f"batches:{week_label(year, week)}"
    conn.execute("INSERT INTO counters (name, value) VALUES (?, 0) ON CONFLICT (name) DO NOTHING", (name,))
    conn.execute("UPDATE counters SET value = value + 1 WHERE name = ?", (name,))
    number = conn.execute("SELECT value FROM counters WHERE name = ?", (name,)).fetchone()["value"]
    if number > MAX_NUMBER:
        raise Conflict(f"brew week {week_label(year, week)} is full")
    return format_code(year, week, number)
EOF

cat > brewery/config.py <<'EOF'
import os
from dataclasses import dataclass

from brewery.errors import ValidationError

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


@dataclass(frozen=True)
class Settings:
    db_path: str = "brewery.db"
    brewhouses: tuple = ("K1", "K2")
    formats_path: str = os.path.join(ROOT, "config", "formats.ini")
    max_yeast_generation: int = 8
    duty_cents_per_litre_of_alcohol: int = 2150

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        defaults = cls()
        brewhouses = tuple(part.strip() for part in env.get("BREWERY_BREWHOUSES", "").split(",") if part.strip())
        return cls(
            db_path=env.get("BREWERY_DB", defaults.db_path),
            brewhouses=brewhouses or defaults.brewhouses,
            formats_path=env.get("BREWERY_FORMATS", defaults.formats_path),
            max_yeast_generation=_positive(env, "BREWERY_MAX_YEAST_GENERATION", defaults.max_yeast_generation),
            duty_cents_per_litre_of_alcohol=_positive(env, "BREWERY_DUTY_CENTS",
                                                      defaults.duty_cents_per_litre_of_alcohol),
        )


def _positive(env, name, default):
    raw = env.get(name)
    if raw is None or raw == "":
        return default
    try:
        value = int(raw)
    except ValueError:
        raise ValidationError(f"{name} must be a whole number, not {raw!r}") from None
    if value <= 0:
        raise ValidationError(f"{name} must be positive, not {raw!r}")
    return value
EOF

cat > brewery/db.py <<'EOF'
import sqlite3

SCHEMA = """
CREATE TABLE IF NOT EXISTS recipes (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    style TEXT NOT NULL,
    abv_tenths INTEGER NOT NULL,
    yeast_strain TEXT NOT NULL,
    shelf_life_days INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS batches (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    code TEXT NOT NULL UNIQUE,
    recipe_id TEXT NOT NULL REFERENCES recipes(id),
    brewhouse TEXT NOT NULL,
    brewed_on TEXT NOT NULL,
    volume_litres INTEGER NOT NULL,
    yeast_generation INTEGER NOT NULL,
    status TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS counters (
    name TEXT PRIMARY KEY,
    value INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS gravity_readings (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    batch_id INTEGER NOT NULL REFERENCES batches(id),
    taken_on TEXT NOT NULL,
    gravity INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS packaging_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    batch_code TEXT NOT NULL,
    format TEXT NOT NULL,
    litres INTEGER NOT NULL,
    packaged_on TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS kegs (
    serial TEXT PRIMARY KEY,
    size_litres INTEGER NOT NULL,
    status TEXT NOT NULL,
    batch_code TEXT,
    customer TEXT,
    returned_on TEXT
);
CREATE TABLE IF NOT EXISTS malt_deliveries (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    lot TEXT NOT NULL,
    malt TEXT NOT NULL,
    kg INTEGER NOT NULL,
    received_on TEXT NOT NULL
);
"""


def connect(path):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA)
    return conn
EOF

cat > brewery/errors.py <<'EOF'
"""Errors the service raises. The API turns them into responses; the CLI prints them."""


class BreweryError(Exception):
    status = 400
    code = "error"

    def __init__(self, message, code=None, field=None):
        super().__init__(message)
        self.message = message
        self.field = field
        if code is not None:
            self.code = code


class ValidationError(BreweryError):
    status = 400
    code = "invalid"


class NotFound(BreweryError):
    status = 404
    code = "not_found"


class Conflict(BreweryError):
    status = 409
    code = "conflict"
EOF

cat > brewery/exports.py <<'EOF'
"""The fixed-width stock file the distributor collects each evening."""
from brewery import packaging


def distributor_lines(conn, day, layout):
    """One line per packaging run of the day: batch code, pack format, litres, date. No separators."""
    batch_width = int(layout["batch_width"])
    format_width = int(layout["format_width"])
    litres_width = int(layout["litres_width"])
    lines = []
    for run in packaging.runs(conn, day=day):
        lines.append(
            run.batch_code.ljust(batch_width)[:batch_width]
            + run.format.ljust(format_width)[:format_width]
            + str(run.litres).rjust(litres_width, "0")[-litres_width:]
            + day.strftime("%Y%m%d"))
    return lines
EOF

cat > brewery/formats.py <<'EOF'
"""The layouts of the files we exchange, read from `config/formats.ini`."""
import configparser

from brewery.errors import ValidationError

REQUIRED = {
    "keg_return": ("separator", "serial", "batch", "date"),
    "distributor_export": ("batch_width", "format_width", "litres_width"),
}


def load(path):
    parser = configparser.ConfigParser(interpolation=None)
    with open(path, encoding="utf-8") as handle:
        parser.read_file(handle)
    formats = {section: dict(parser[section]) for section in parser.sections()}
    for section, names in REQUIRED.items():
        missing = [name for name in names if name not in formats.get(section, {})]
        if missing:
            raise ValidationError(f"{path}: [{section}] is missing {', '.join(missing)}")
    return formats
EOF

cat > brewery/gravity.py <<'EOF'
"""Gravity readings. A gravity is stored as an integer: 1.048 is 1048."""
import datetime
from decimal import ROUND_HALF_UP, Decimal

from brewery.errors import ValidationError
from brewery.models import GravityReading

LOWEST, HIGHEST = 990, 1150
ABV_FACTOR = Decimal("131.25")


def record(conn, batch, gravity, day):
    if isinstance(gravity, bool) or not isinstance(gravity, int) or not LOWEST <= gravity <= HIGHEST:
        raise ValidationError(f"gravity must be a whole number from {LOWEST} to {HIGHEST}", field="gravity")
    conn.execute("INSERT INTO gravity_readings (batch_id, taken_on, gravity) VALUES (?, ?, ?)",
                 (batch.id, day.isoformat(), gravity))
    return GravityReading(batch.id, day, gravity)


def readings(conn, batch):
    rows = conn.execute("SELECT * FROM gravity_readings WHERE batch_id = ? ORDER BY id", (batch.id,))
    return [GravityReading(row["batch_id"], datetime.date.fromisoformat(row["taken_on"]), row["gravity"])
            for row in rows]


def abv(original, final):
    """Alcohol by volume, in percent to one decimal place, from the first and the latest gravity."""
    return (Decimal(original - final) * ABV_FACTOR / 1000).quantize(Decimal("0.1"), rounding=ROUND_HALF_UP)


def attenuation(original, final):
    """How much of the sugar the yeast has eaten, as a whole percentage."""
    if original <= 1000:
        return 0
    share = Decimal(original - final) / Decimal(original - 1000) * 100
    return int(share.quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def summary(conn, batch):
    taken = readings(conn, batch)
    if not taken:
        return {"readings": 0, "original": None, "latest": None, "abv": None, "attenuation": None}
    original, latest = taken[0].gravity, taken[-1].gravity
    return {"readings": len(taken), "original": original, "latest": latest, "abv": str(abv(original, latest)),
            "attenuation": attenuation(original, latest)}
EOF

cat > brewery/kegs.py <<'EOF'
"""Kegs: registered once, then out to a customer with a batch in them and back again."""
import datetime
import re

from brewery.errors import Conflict, NotFound, ValidationError
from brewery.models import Keg

EMPTY = "EMPTY"
OUT = "OUT"
SIZES = (20, 30, 50)
SERIAL = re.compile(r"KEG-\d{4}")
RETURN_FIELDS = ("serial", "batch", "date")


def _keg(row):
    returned = datetime.date.fromisoformat(row["returned_on"]) if row["returned_on"] else None
    return Keg(row["serial"], row["size_litres"], row["status"], row["batch_code"], row["customer"], returned)


def register(conn, serial, size_litres):
    if not isinstance(serial, str) or not SERIAL.fullmatch(serial):
        raise ValidationError("serial must look like KEG-0153", field="serial")
    if size_litres not in SIZES:
        raise ValidationError(f"size_litres must be one of {SIZES}", field="size_litres")
    if conn.execute("SELECT 1 FROM kegs WHERE serial = ?", (serial,)).fetchone():
        raise Conflict(f"keg {serial} is already registered")
    conn.execute("INSERT INTO kegs (serial, size_litres, status) VALUES (?, ?, ?)", (serial, size_litres, EMPTY))
    return get(conn, serial)


def get(conn, serial):
    row = conn.execute("SELECT * FROM kegs WHERE serial = ?", (serial,)).fetchone()
    if row is None:
        raise NotFound(f"no keg {serial}", field="serial")
    return _keg(row)


def ship(conn, keg, batch, customer):
    if keg.status != EMPTY:
        raise Conflict(f"keg {keg.serial} is already out with {keg.customer}")
    conn.execute("UPDATE kegs SET status = ?, batch_code = ?, customer = ?, returned_on = NULL WHERE serial = ?",
                 (OUT, batch.code, customer, keg.serial))
    return get(conn, keg.serial)


def out_with(conn, batch_codes):
    """The kegs out in the trade holding any of these batches."""
    if not batch_codes:
        return []
    marks = ", ".join("?" for _ in batch_codes)
    rows = conn.execute(f"SELECT * FROM kegs WHERE status = ? AND batch_code IN ({marks}) ORDER BY serial",
                        (OUT, *batch_codes))
    return [_keg(row) for row in rows]


def import_returns(conn, lines, layout):
    """Book in the kegs a dock scanner file says came back.

    A line names the keg, the batch on its collar and the day. Lines the scanner misread, and lines that do
    not agree with what we shipped, are skipped and counted: the dock re-scans those kegs by hand.
    """
    returned, skipped = 0, 0
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(layout["separator"])
        if len(parts) != len(RETURN_FIELDS) or not all(
                re.fullmatch(layout[name], part) for name, part in zip(RETURN_FIELDS, parts)):
            skipped += 1
            continue
        serial, batch_code, day = parts
        row = conn.execute("SELECT status, batch_code FROM kegs WHERE serial = ?", (serial,)).fetchone()
        if row is None or row["status"] != OUT or row["batch_code"] != batch_code:
            skipped += 1
            continue
        conn.execute("UPDATE kegs SET status = ?, batch_code = NULL, customer = NULL, returned_on = ? WHERE serial = ?",
                     (EMPTY, day, serial))
        returned += 1
    return {"returned": returned, "skipped": skipped}
EOF

cat > brewery/labels.py <<'EOF'
"""The text printed on the labels of a batch."""
import datetime

from brewery import codes


def best_before(batch, recipe):
    return batch.brewed_on + datetime.timedelta(days=recipe.shelf_life_days)


def label(batch, recipe):
    parsed = codes.parse_code(batch.code)
    return {
        "batch": batch.code,
        "lines": [
            recipe.name.upper(),
            f"{recipe.style}, {recipe.abv_tenths / 10:.1f}% ABV",
            f"Batch {batch.code}",
            f"Brewed week {parsed.week:02d}/{parsed.year}",
            f"Best before {best_before(batch, recipe).isoformat()}",
        ],
    }
EOF

cat > brewery/malt.py <<'EOF'
"""Malt deliveries.

The lot number on a sack is the maltings' own: a kiln letter, the two-digit year and week the malt was
kilned, and a two-digit load number. We only read the week out of it, to know when the malt gets too old.
"""
import datetime
import re

from brewery.errors import Conflict, ValidationError
from brewery.models import MaltDelivery

LOT = re.compile(r"[A-Z]\d{6}")
USE_WITHIN_WEEKS = 26


def kilned_week(lot):
    if not isinstance(lot, str) or not LOT.fullmatch(lot):
        raise ValidationError("lot must be a maltings lot number like M264507", field="lot")
    year, week = 2000 + int(lot[1:3]), int(lot[3:5])
    try:
        datetime.date.fromisocalendar(year, week, 1)
    except ValueError:
        raise ValidationError(f"lot {lot} names week {week}, which does not exist", field="lot") from None
    return year, week


def use_by(lot):
    year, week = kilned_week(lot)
    return datetime.date.fromisocalendar(year, week, 1) + datetime.timedelta(weeks=USE_WITHIN_WEEKS)


def record_delivery(conn, lot, malt, kg, day):
    if not isinstance(malt, str) or not malt.strip():
        raise ValidationError("malt is required", field="malt")
    if isinstance(kg, bool) or not isinstance(kg, int) or kg <= 0:
        raise ValidationError("kg must be a positive whole number", field="kg")
    if use_by(lot) < day:
        raise Conflict(f"lot {lot} was past its use-by date on {use_by(lot).isoformat()}")
    cursor = conn.execute("INSERT INTO malt_deliveries (lot, malt, kg, received_on) VALUES (?, ?, ?, ?)",
                          (lot, malt.strip(), kg, day.isoformat()))
    return MaltDelivery(cursor.lastrowid, lot, malt.strip(), kg, day)


def lot_summary(conn, lot):
    year, week = kilned_week(lot)
    row = conn.execute("SELECT COALESCE(SUM(kg), 0) AS kg, COUNT(*) AS deliveries FROM malt_deliveries WHERE lot = ?",
                       (lot,)).fetchone()
    return {"lot": lot, "kilned_week": f"{year}-W{week:02d}", "use_by": use_by(lot).isoformat(),
            "deliveries": row["deliveries"], "kg_received": row["kg"]}
EOF

cat > brewery/models.py <<'EOF'
import datetime
from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class Recipe:
    id: str
    name: str
    style: str
    abv_tenths: int
    yeast_strain: str
    shelf_life_days: int


@dataclass(frozen=True)
class Batch:
    id: int
    code: str
    recipe_id: str
    brewhouse: str
    brewed_on: datetime.date
    volume_litres: int
    yeast_generation: int
    status: str


@dataclass(frozen=True)
class GravityReading:
    batch_id: int
    taken_on: datetime.date
    gravity: int


@dataclass(frozen=True)
class PackagingRun:
    id: int
    batch_code: str
    format: str
    litres: int
    packaged_on: datetime.date


@dataclass(frozen=True)
class Keg:
    serial: str
    size_litres: int
    status: str
    batch_code: Optional[str]
    customer: Optional[str]
    returned_on: Optional[datetime.date]


@dataclass(frozen=True)
class MaltDelivery:
    id: int
    lot: str
    malt: str
    kg: int
    received_on: datetime.date
EOF

cat > brewery/packaging.py <<'EOF'
"""Packaging runs: a share of a batch going into kegs, bottles or cans on one day."""
import datetime

from brewery import batches
from brewery.errors import Conflict, ValidationError
from brewery.models import PackagingRun

FORMATS = ("KEG", "BTL", "CAN")


def _run(row):
    return PackagingRun(row["id"], row["batch_code"], row["format"], row["litres"],
                        datetime.date.fromisoformat(row["packaged_on"]))


def packaged_litres(conn, batch_code):
    row = conn.execute("SELECT COALESCE(SUM(litres), 0) AS litres FROM packaging_runs WHERE batch_code = ?",
                       (batch_code,)).fetchone()
    return row["litres"]


def record_run(conn, batch, fmt, litres, day):
    if fmt not in FORMATS:
        raise ValidationError(f"format must be one of {', '.join(FORMATS)}", field="format")
    if isinstance(litres, bool) or not isinstance(litres, int) or litres <= 0:
        raise ValidationError("litres must be a positive whole number", field="litres")
    if batch.status == batches.DUMPED:
        raise Conflict(f"batch {batch.code} was dumped")
    left = batch.volume_litres - packaged_litres(conn, batch.code)
    if litres > left:
        raise Conflict(f"batch {batch.code} has only {left} litres left to package")
    cursor = conn.execute("INSERT INTO packaging_runs (batch_code, format, litres, packaged_on) VALUES (?, ?, ?, ?)",
                          (batch.code, fmt, litres, day.isoformat()))
    return PackagingRun(cursor.lastrowid, batch.code, fmt, litres, day)


def runs(conn, batch_code=None, day=None):
    """Packaging runs in the order they were recorded, optionally for one batch or one day."""
    clauses, values = [], []
    if batch_code is not None:
        clauses.append("batch_code = ?")
        values.append(batch_code)
    if day is not None:
        clauses.append("packaged_on = ?")
        values.append(day.isoformat())
    where = f" WHERE {' AND '.join(clauses)}" if clauses else ""
    return [_run(row) for row in conn.execute(f"SELECT * FROM packaging_runs{where} ORDER BY id", values)]
EOF

cat > brewery/recall.py <<'EOF'
"""Recalls.

When an ingredient delivery turns out to be bad, quality asks which beer was brewed in the week it was used
and where that beer is now.
"""
import datetime

from brewery import batches, kegs, packaging
from brewery.errors import ValidationError


def _bounds(year, week):
    stem = "B%02d%02d" % (year % 100, week)
    return stem + "00", stem + "99"


def batches_in_week(conn, year, week):
    try:
        datetime.date.fromisocalendar(year, week, 1)
    except (TypeError, ValueError):
        raise ValidationError(f"there is no brew week {week!r} in {year!r}", field="week") from None
    low, high = _bounds(year, week)
    rows = conn.execute("SELECT * FROM batches WHERE code BETWEEN ? AND ? ORDER BY id", (low, high))
    return [batches.from_row(row) for row in rows]


def recall(conn, year, week):
    """Everything quality needs to pull a brew week: its batches, what was packaged, and the kegs still out."""
    found = batches_in_week(conn, year, week)
    wanted = [batch.code for batch in found]
    return {
        "batches": found,
        "litres_packaged": sum(packaging.packaged_litres(conn, code) for code in wanted),
        "kegs": kegs.out_with(conn, wanted),
    }
EOF

cat > brewery/recipes.py <<'EOF'
from brewery.errors import NotFound
from brewery.models import Recipe


def _recipe(row):
    return Recipe(row["id"], row["name"], row["style"], row["abv_tenths"], row["yeast_strain"],
                  row["shelf_life_days"])


def insert(conn, recipe):
    conn.execute(
        "INSERT INTO recipes (id, name, style, abv_tenths, yeast_strain, shelf_life_days) VALUES (?, ?, ?, ?, ?, ?)",
        (recipe.id, recipe.name, recipe.style, recipe.abv_tenths, recipe.yeast_strain, recipe.shelf_life_days))
    return recipe


def get(conn, recipe_id):
    row = conn.execute("SELECT * FROM recipes WHERE id = ?", (recipe_id,)).fetchone()
    if row is None:
        raise NotFound(f"no recipe {recipe_id!r}", field="recipe")
    return _recipe(row)


def list_all(conn):
    return [_recipe(row) for row in conn.execute("SELECT * FROM recipes ORDER BY id")]


def strains(conn):
    return [row["yeast_strain"] for row in conn.execute("SELECT DISTINCT yeast_strain FROM recipes ORDER BY 1")]
EOF

cat > brewery/reports.py <<'EOF'
"""Production reports for the Monday planning meeting."""
from brewery import batches, packaging


def packaged_by_brew_week(conn):
    """Litres packaged so far, by the week the beer was brewed in. Oldest brew week first."""
    totals = {}
    for run in packaging.runs(conn):
        week = f"20{run.batch_code[1:3]}-W{run.batch_code[3:5]}"
        totals[week] = totals.get(week, 0) + run.litres
    return [{"week": week, "litres": totals[week]} for week in sorted(totals)]


def brewhouse_output(conn):
    """Batches and litres brewed in each brewhouse, dumped batches left out."""
    rows = conn.execute(
        "SELECT brewhouse, COUNT(*) AS batches, SUM(volume_litres) AS litres FROM batches "
        "WHERE status != ? GROUP BY brewhouse ORDER BY brewhouse", (batches.DUMPED,))
    return [{"brewhouse": row["brewhouse"], "batches": row["batches"], "litres": row["litres"]} for row in rows]


def status_counts(conn):
    rows = conn.execute("SELECT status, COUNT(*) AS batches FROM batches GROUP BY status")
    counts = {row["status"]: row["batches"] for row in rows}
    return {status: counts.get(status, 0) for status in batches.NEXT}
EOF

cat > brewery/seed.py <<'EOF'
"""The recipes and kegs a new database starts with."""
from brewery import kegs, recipes
from brewery.models import Recipe

RECIPES = (
    Recipe("pale", "Marrowfen Pale", "Pale ale", 45, "ALE-1", 120),
    Recipe("stout", "Black Sluice Stout", "Stout", 52, "ALE-1", 180),
    Recipe("lager", "Reedbed Lager", "Lager", 48, "LAG-2", 150),
    Recipe("saison", "Samphire Saison", "Saison", 61, "SAI-3", 240),
)
KEGS = tuple((f"KEG-{number:04d}", 50 if number % 2 else 30) for number in range(101, 111))


def seed(service):
    """Add what is missing. Safe to run again."""
    conn = service.conn
    with conn:
        have = {recipe.id for recipe in recipes.list_all(conn)}
        for recipe in RECIPES:
            if recipe.id not in have:
                recipes.insert(conn, recipe)
        for serial, size in KEGS:
            if conn.execute("SELECT 1 FROM kegs WHERE serial = ?", (serial,)).fetchone() is None:
                kegs.register(conn, serial, size)
    return {"recipes": len(RECIPES) - len(have)}
EOF

cat > brewery/service.py <<'EOF'
"""The facade the API and the CLI share. Every write happens in one transaction."""
from brewery import (batches, codes, exports, formats, gravity, kegs, labels, malt, packaging, recall, recipes,
                     reports, yeast)
from brewery.clock import SystemClock
from brewery.config import Settings
from brewery.db import connect
from brewery.errors import Conflict, NotFound, ValidationError

MAX_BATCH_LITRES = 6000


class BreweryService:
    def __init__(self, conn, clock, settings, layouts):
        self.conn = conn
        self.clock = clock
        self.settings = settings
        self.layouts = layouts

    # Batches

    def start_batch(self, recipe_id, brewhouse, volume_litres):
        if brewhouse not in self.settings.brewhouses:
            raise ValidationError(f"brewhouse must be one of {', '.join(self.settings.brewhouses)}",
                                  field="brewhouse")
        if isinstance(volume_litres, bool) or not isinstance(volume_litres, int) \
                or not 0 < volume_litres <= MAX_BATCH_LITRES:
            raise ValidationError(f"volume_litres must be a whole number up to {MAX_BATCH_LITRES}",
                                  field="volume_litres")
        with self.conn:
            recipe = recipes.get(self.conn, recipe_id)
            day = self.clock.today()
            generation = yeast.next_generation(self.conn, recipe.yeast_strain, self.settings)
            code = codes.next_code(self.conn, day)
            return batches.insert(self.conn, code, recipe.id, brewhouse, day, volume_litres, generation)

    def get_batch(self, code):
        return batches.by_code(self.conn, code)

    def list_batches(self, status=None):
        if status is not None and status not in batches.NEXT:
            raise ValidationError(f"unknown status {status!r}", field="status")
        return batches.list_all(self.conn, status)

    def move_batch(self, code, status):
        with self.conn:
            return batches.move(self.conn, batches.by_code(self.conn, code), status)

    def label(self, code):
        batch = batches.by_code(self.conn, code)
        return labels.label(batch, recipes.get(self.conn, batch.recipe_id))

    # Gravity

    def record_gravity(self, code, reading):
        with self.conn:
            batch = batches.by_code(self.conn, code)
            if batch.status != batches.FERMENTING:
                raise Conflict(f"batch {batch.code} is no longer fermenting")
            gravity.record(self.conn, batch, reading, self.clock.today())
            return gravity.summary(self.conn, batch)

    def gravity_summary(self, code):
        return gravity.summary(self.conn, batches.by_code(self.conn, code))

    # Packaging and kegs

    def package(self, code, fmt, litres):
        with self.conn:
            batch = batches.by_code(self.conn, code)
            return packaging.record_run(self.conn, batch, fmt, litres, self.clock.today())

    def packaging_runs(self, code):
        return packaging.runs(self.conn, batch_code=batches.by_code(self.conn, code).code)

    def register_keg(self, serial, size_litres):
        with self.conn:
            return kegs.register(self.conn, serial, size_litres)

    def get_keg(self, serial):
        return kegs.get(self.conn, serial)

    def ship_keg(self, serial, code, customer):
        if not isinstance(customer, str) or not customer.strip():
            raise ValidationError("customer is required", field="customer")
        with self.conn:
            batch = batches.by_code(self.conn, code)
            if batch.status == batches.DUMPED:
                raise Conflict(f"batch {batch.code} was dumped")
            return kegs.ship(self.conn, kegs.get(self.conn, serial), batch, customer.strip())

    def import_keg_returns(self, lines):
        with self.conn:
            return kegs.import_returns(self.conn, lines, self.layouts["keg_return"])

    # Yeast, malt, recalls

    def yeast_status(self, strain):
        if strain not in recipes.strains(self.conn):
            raise NotFound(f"no recipe uses yeast strain {strain!r}", field="strain")
        return yeast.status(self.conn, strain, self.settings)

    def record_malt_delivery(self, lot, name, kg):
        with self.conn:
            return malt.record_delivery(self.conn, lot, name, kg, self.clock.today())

    def malt_lot(self, lot):
        return malt.lot_summary(self.conn, lot)

    def recall(self, year, week):
        return recall.recall(self.conn, year, week)

    # Reports and files

    def packaged_by_brew_week(self):
        return reports.packaged_by_brew_week(self.conn)

    def production_report(self):
        return {"brewhouses": reports.brewhouse_output(self.conn), "statuses": reports.status_counts(self.conn)}

    def distributor_export(self, day=None):
        return exports.distributor_lines(self.conn, day or self.clock.today(), self.layouts["distributor_export"])


def open_service(path=None, clock=None, settings=None):
    settings = settings or Settings.from_env()
    conn = connect(path or settings.db_path)
    return BreweryService(conn, clock or SystemClock(), settings, formats.load(settings.formats_path))
EOF

cat > brewery/yeast.py <<'EOF'
"""Yeast generations.

Yeast is harvested from the newest batch of a strain and pitched into the next one, so each batch is one
generation on from the batch before it. After `max_yeast_generation` re-pitches the strain is started again
from a fresh culture, which is generation 1.
"""
from brewery import batches


def latest_batch(conn, strain):
    """The newest batch fermented with this strain that still has yeast to harvest, or None."""
    row = conn.execute(
        "SELECT b.* FROM batches b JOIN recipes r ON r.id = b.recipe_id "
        "WHERE r.yeast_strain = ? AND b.status != ? ORDER BY b.code DESC LIMIT 1",
        (strain, batches.DUMPED)).fetchone()
    return batches.from_row(row) if row else None


def next_generation(conn, strain, settings):
    latest = latest_batch(conn, strain)
    if latest is None or latest.yeast_generation >= settings.max_yeast_generation:
        return 1
    return latest.yeast_generation + 1


def status(conn, strain, settings):
    latest = latest_batch(conn, strain)
    return {
        "strain": strain,
        "latest_batch": latest.code if latest else None,
        "generation": latest.yeast_generation if latest else None,
        "next_generation": next_generation(conn, strain, settings),
    }
EOF

cat > config/formats.ini <<'EOF'
# The layouts of the files we exchange with the dock scanner and the distributor.
# See docs/operations.md for who reads and writes each one.

[keg_return]
separator = ;
serial = KEG-[0-9]{4}
batch = [A-Z][0-9]{6}
date = 20[0-9]{2}-[01][0-9]-[0-3][0-9]

[distributor_export]
batch_width = 12
format_width = 3
litres_width = 6
EOF

cat > docs/operations.md <<'EOF'
# Operations

## Production set-up

The brewhouse office runs one copy of this code on the office server. The database is a single SQLite file.

| Variable | Meaning | Default |
| --- | --- | --- |
| `BREWERY_DB` | Path of the database file. | `brewery.db` |
| `BREWERY_BREWHOUSES` | Comma-separated brewhouse codes a batch may be brewed in. | `K1,K2` |
| `BREWERY_FORMATS` | Path of the file-format settings. | `config/formats.ini` |
| `BREWERY_MAX_YEAST_GENERATION` | Re-pitches before a strain is started again from a fresh culture. | `8` |
| `BREWERY_DUTY_CENTS` | Duty in cents per litre of pure alcohol. | `2150` |

K1 is the original brewhouse. K2 was commissioned in December 2026.

## Files we exchange

- **Keg returns.** The dock scanner writes one line per keg that comes back: the keg serial, the batch code
  on the keg collar and the date, separated by semicolons. The office loads the file with
  `python3 -m brewery returns <file>` or the scanner posts it to `/kegs/returns`. The scanner misreads worn
  collars now and then, so lines that do not look right are skipped and counted, not refused. The field
  patterns are in `config/formats.ini`.
- **Distributor stock file.** Harbourline Drinks collects a fixed-width file of the day's packaging runs
  (`python3 -m brewery export`). Each line is exactly 29 characters: batch code in columns 1 to 12, pack
  format in 13 to 15, litres zero-padded in 16 to 21, and the date as `YYYYMMDD` in 22 to 29. Their import
  refuses the whole file if any line has another length. The widths are in `config/formats.ini`.
- **Malt deliveries.** Lot numbers on malt sacks are Harrow and Pike Maltings' own: a kiln letter, the
  two-digit year and week the malt was kilned, and a two-digit load number. Malt is used within 26 weeks of
  kilning.

## Scheduled jobs

| When | Command | What it is for |
| --- | --- | --- |
| 06:00 daily | `scripts/tank_board.py --db $BREWERY_DB` | The list of batches in tank, printed for the brewhouse wall. |
| 18:30 daily | `python3 -m brewery export` | The distributor stock file. |
| 07:00 on the 2nd | `scripts/duty_return.py --db $BREWERY_DB --month <last month>` | The figures finance copies into the beer duty return. |

The jobs read the database directly. They do not go through the API.

## Backups

The database file is copied to the office NAS every night by the server's own backup job. Nothing in this
repository takes part in that.
EOF

cat > scripts/duty_return.py <<'EOF'
#!/usr/bin/env python3
"""The figures for the monthly beer duty return.

    scripts/duty_return.py --db /srv/brewery/brewery.db --month 2026-11

Duty is owed on beer when it is packaged, on the litres of pure alcohol in it. Finance copies the totals this
prints into the return. See docs/operations.md for when it runs.
"""
import argparse
import os
import re
import sqlite3
import sys
from decimal import ROUND_HALF_UP, Decimal

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir))

from brewery.config import Settings  # noqa: E402

RUNS = """
SELECT p.batch_code AS lot, p.format AS pack, p.litres AS litres, r.abv_tenths AS abv_tenths
FROM packaging_runs p
LEFT JOIN batches b ON b.code = p.batch_code
LEFT JOIN recipes r ON r.id = b.recipe_id
WHERE substr(p.packaged_on, 1, 7) = ?
ORDER BY p.id
"""
CENT = Decimal("0.01")


def for_sale(lot):
    """Whether a packaging row is beer brewed for sale.

    Trial brews from the pilot kit were keyed into the table by hand under names like `PILOT 3`. They are
    given away at the brewery and are not on the return.
    """
    return len(lot) == 7 and lot[1:].isdigit()


def collect(conn, month):
    """Litres packaged in the month by pack format, and the litres of pure alcohol in them."""
    runs, by_pack, alcohol = 0, {}, Decimal(0)
    for row in conn.execute(RUNS, (month,)):
        if not for_sale(row["lot"]) or row["abv_tenths"] is None:
            continue
        runs += 1
        by_pack[row["pack"]] = by_pack.get(row["pack"], 0) + row["litres"]
        alcohol += Decimal(row["litres"]) * row["abv_tenths"] / 1000
    return runs, by_pack, alcohol


def render(month, runs, by_pack, alcohol, settings):
    duty = (alcohol * settings.duty_cents_per_litre_of_alcohol / 100).quantize(CENT, rounding=ROUND_HALF_UP)
    lines = [f"Beer duty return {month}", f"Packaging runs: {runs}",
             f"Litres packaged: {sum(by_pack.values())}"]
    lines += [f"  {pack}: {by_pack[pack]}" for pack in sorted(by_pack)]
    lines += [f"Litres of pure alcohol: {alcohol.quantize(CENT, rounding=ROUND_HALF_UP)}", f"Duty due: {duty}"]
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", required=True)
    parser.add_argument("--month", required=True, help="the month to report, as YYYY-MM")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", args.month):
        parser.error("--month must look like 2026-11")
    conn = sqlite3.connect(args.db)
    conn.row_factory = sqlite3.Row
    try:
        runs, by_pack, alcohol = collect(conn, args.month)
    finally:
        conn.close()
    print(render(args.month, runs, by_pack, alcohol, Settings.from_env()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF

cat > scripts/tank_board.py <<'EOF'
#!/usr/bin/env python3
"""The list of batches in tank, printed each morning for the brewhouse wall.

    scripts/tank_board.py --db /srv/brewery/brewery.db [--date 2026-12-01]
"""
import argparse
import datetime
import sqlite3
import sys

IN_TANK = ("FERMENTING", "CONDITIONING")
BOARD = """
SELECT b.code, b.brewhouse, b.brewed_on, b.status, r.name
FROM batches b JOIN recipes r ON r.id = b.recipe_id
WHERE b.status IN (?, ?)
ORDER BY b.brewed_on, b.id
"""


def board(conn, today):
    lines = [f"In tank on {today.isoformat()}"]
    for row in conn.execute(BOARD, IN_TANK):
        days = (today - datetime.date.fromisoformat(row["brewed_on"])).days
        lines.append(f"{row['brewhouse']}  {row['code']:<14}{row['name']:<22}{row['status']:<14}day {days}")
    if len(lines) == 1:
        lines.append("Nothing in tank.")
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", required=True)
    parser.add_argument("--date", type=datetime.date.fromisoformat, default=None)
    args = parser.parse_args(argv)
    conn = sqlite3.connect(args.db)
    conn.row_factory = sqlite3.Row
    try:
        print(board(conn, args.date or datetime.date.today()))
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/helpers.py <<'EOF'
import datetime

from brewery import batches, packaging
from brewery.clock import FixedClock
from brewery.config import Settings
from brewery.seed import seed
from brewery.service import open_service

DAY = datetime.date(2026, 12, 1)  # a Tuesday in brew week 49
D = datetime.date.fromisoformat

# A small season of history: code, recipe, brewhouse, brewed on, litres, yeast generation.
SEASON = (
    ("B264601", "pale", "K1", "2026-11-10", 2000, 1),
    ("B264602", "lager", "K1", "2026-11-12", 1800, 1),
    ("B264701", "stout", "K1", "2026-11-17", 2000, 2),
    ("B264702", "saison", "K1", "2026-11-19", 1200, 1),
    ("B264801", "pale", "K1", "2026-11-24", 2000, 3),
    ("B264802", "lager", "K1", "2026-11-26", 1800, 2),
)
# Its packaging runs: code, format, litres, packaged on.
SEASON_RUNS = (
    ("B264601", "KEG", 800, "2026-11-24"),
    ("B264601", "BTL", 1100, "2026-11-25"),
    ("B264602", "CAN", 1500, "2026-11-27"),
    ("B264701", "KEG", 900, "2026-11-30"),
    ("B264702", "BTL", 1000, "2026-11-30"),
    ("B264801", "KEG", 600, "2026-12-01"),
)


def make_service(test, day=DAY, settings=None):
    """A seeded service on an in-memory database, closed when the test ends."""
    service = open_service(":memory:", clock=FixedClock(day), settings=settings or Settings())
    seed(service)
    test.addCleanup(service.conn.close)
    return service


def load_season(service):
    """Put the season straight into the tables and return its batches by code."""
    made = {}
    with service.conn:
        for code, recipe, brewhouse, brewed_on, litres, generation in SEASON:
            made[code] = batches.insert(service.conn, code, recipe, brewhouse, D(brewed_on), litres, generation)
        for code, fmt, litres, day in SEASON_RUNS:
            packaging.record_run(service.conn, made[code], fmt, litres, D(day))
    return made
EOF

cat > tests/test_api.py <<'EOF'
import unittest

from brewery.api.app import handle
from tests.helpers import load_season, make_service

BATCH = {"recipe": "pale", "brewhouse": "K1", "volume_litres": 2000}


class ApiCase(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def call(self, method, path, body=None, query=None, expect=200):
        status, document = handle(self.service, method, path, body, query)
        self.assertEqual(status, expect, document)
        return document


class BatchApiTest(ApiCase):
    def test_start_batch(self):
        batch = self.call("POST", "/batches", BATCH, expect=201)
        self.assertEqual((batch["code"], batch["recipe"], batch["brewhouse"]), ("B264901", "pale", "K1"))
        self.assertEqual((batch["brewed_on"], batch["status"], batch["yeast_generation"]),
                         ("2026-12-01", "FERMENTING", 1))

    def test_start_batch_needs_every_field(self):
        for name in BATCH:
            body = {key: value for key, value in BATCH.items() if key != name}
            error = self.call("POST", "/batches", body, expect=400)["error"]
            self.assertEqual((error["code"], error["field"]), ("missing", name))

    def test_unknown_recipe(self):
        self.assertEqual(self.call("POST", "/batches", {**BATCH, "recipe": "porter"}, expect=404)["error"]["code"],
                         "not_found")

    def test_show_batch(self):
        created = self.call("POST", "/batches", BATCH, expect=201)
        self.call("POST", f"/batches/{created['code']}/gravity", {"gravity": 1048}, expect=201)
        self.call("POST", f"/batches/{created['code']}/packaging", {"format": "KEG", "litres": 600}, expect=201)
        shown = self.call("GET", f"/batches/{created['code']}")
        self.assertEqual((shown["id"], shown["code"]), (created["id"], created["code"]))
        self.assertEqual(shown["gravity"]["original"], 1048)
        self.assertEqual([(run["format"], run["litres"]) for run in shown["packaging"]], [("KEG", 600)])

    def test_show_refuses_things_that_are_not_batch_codes(self):
        for bad in ("264901", "B2649", "b264901", "B265501", "KEG-0101"):
            error = self.call("GET", f"/batches/{bad}", expect=400)["error"]
            self.assertEqual(error["code"], "bad_batch_code", bad)

    def test_show_unknown_batch(self):
        self.assertEqual(self.call("GET", "/batches/B264999", expect=404)["error"]["code"], "not_found")

    def test_list_batches(self):
        first = self.call("POST", "/batches", BATCH, expect=201)
        second = self.call("POST", "/batches", {**BATCH, "recipe": "stout"}, expect=201)
        self.call("POST", f"/batches/{second['code']}/status", {"status": "CONDITIONING"})
        self.assertEqual([batch["code"] for batch in self.call("GET", "/batches")["batches"]],
                         [first["code"], second["code"]])
        fermenting = self.call("GET", "/batches", query={"status": "FERMENTING"})["batches"]
        self.assertEqual([batch["code"] for batch in fermenting], [first["code"]])

    def test_status_cannot_skip_ahead(self):
        created = self.call("POST", "/batches", BATCH, expect=201)
        error = self.call("POST", f"/batches/{created['code']}/status", {"status": "PACKAGED"}, expect=409)["error"]
        self.assertEqual(error["code"], "conflict")

    def test_label(self):
        created = self.call("POST", "/batches", BATCH, expect=201)
        label = self.call("GET", f"/batches/{created['code']}/label")
        self.assertEqual(label["lines"][2:4], [f"Batch {created['code']}", "Brewed week 49/2026"])

    def test_gravity_summary_comes_back(self):
        created = self.call("POST", "/batches", BATCH, expect=201)
        self.call("POST", f"/batches/{created['code']}/gravity", {"gravity": 1048}, expect=201)
        summary = self.call("POST", f"/batches/{created['code']}/gravity", {"gravity": 1010}, expect=201)
        self.assertEqual((summary["readings"], summary["abv"]), (2, "5.0"))

    def test_packaging_more_than_was_brewed(self):
        created = self.call("POST", "/batches", BATCH, expect=201)
        self.call("POST", f"/batches/{created['code']}/packaging", {"format": "KEG", "litres": 2001}, expect=409)


class KegApiTest(ApiCase):
    def test_register_show_and_ship(self):
        self.call("POST", "/kegs", {"serial": "KEG-0153", "size_litres": 30}, expect=201)
        self.assertEqual(self.call("GET", "/kegs/KEG-0153")["status"], "EMPTY")
        batch = self.call("POST", "/batches", BATCH, expect=201)
        keg = self.call("POST", "/kegs/KEG-0153/ship", {"batch": batch["code"], "customer": "The Heron"})
        self.assertEqual((keg["status"], keg["batch"], keg["customer"]), ("OUT", batch["code"], "The Heron"))

    def test_ship_needs_a_batch_code(self):
        error = self.call("POST", "/kegs/KEG-0101/ship", {"batch": "pale ale", "customer": "The Heron"},
                          expect=400)["error"]
        self.assertEqual((error["code"], error["field"]), ("bad_batch_code", "batch"))

    def test_ship_unknown_batch(self):
        self.call("POST", "/kegs/KEG-0101/ship", {"batch": "B264999", "customer": "The Heron"}, expect=404)

    def test_returns_upload(self):
        load_season(self.service)
        self.call("POST", "/kegs/KEG-0101/ship", {"batch": "B264601", "customer": "The Heron"})
        result = self.call("POST", "/kegs/returns", {"lines": ["KEG-0101;B264601;2026-12-01", "smudged"]})
        self.assertEqual(result, {"returned": 1, "skipped": 1})
        self.assertEqual(self.call("GET", "/kegs/KEG-0101")["returned_on"], "2026-12-01")

    def test_returns_upload_must_be_lines(self):
        self.call("POST", "/kegs/returns", {"lines": "KEG-0101;B264601;2026-12-01"}, expect=400)


class OtherApiTest(ApiCase):
    def test_yeast(self):
        load_season(self.service)
        self.assertEqual(self.call("GET", "/yeast/LAG-2"),
                         {"strain": "LAG-2", "latest_batch": "B264802", "generation": 2, "next_generation": 3})
        self.call("GET", "/yeast/WLP-9", expect=404)

    def test_malt_delivery_and_lot(self):
        delivery = self.call("POST", "/malt/deliveries", {"lot": "M264507", "malt": "Maris Otter", "kg": 750},
                             expect=201)
        self.assertEqual((delivery["lot"], delivery["received_on"]), ("M264507", "2026-12-01"))
        self.assertEqual(self.call("GET", "/malt/lots/M264507")["kg_received"], 750)
        self.call("GET", "/malt/lots/sack-12", expect=400)

    def test_recall(self):
        load_season(self.service)
        self.call("POST", "/kegs/KEG-0104/ship", {"batch": "B264701", "customer": "Quay Street Taps"})
        found = self.call("GET", "/recall", query={"year": "2026", "week": "47"})
        self.assertEqual([batch["code"] for batch in found["batches"]], ["B264701", "B264702"])
        self.assertEqual((found["litres_packaged"], [keg["serial"] for keg in found["kegs"]]), (1900, ["KEG-0104"]))

    def test_recall_needs_a_year_and_a_week(self):
        self.assertEqual(self.call("GET", "/recall", query={"year": "2026"}, expect=400)["error"]["field"], "week")
        self.call("GET", "/recall", query={"year": "2026", "week": "fifty"}, expect=400)
        self.call("GET", "/recall", query={"year": "2026", "week": "60"}, expect=400)

    def test_reports(self):
        load_season(self.service)
        weeks = self.call("GET", "/reports/packaged-by-brew-week")["weeks"]
        self.assertEqual(weeks[0], {"week": "2026-W46", "litres": 3400})
        report = self.call("GET", "/reports/production")
        self.assertEqual(report["brewhouses"], [{"brewhouse": "K1", "batches": 6, "litres": 10800}])

    def test_distributor_export(self):
        load_season(self.service)
        self.assertEqual(self.call("GET", "/exports/distributor")["lines"], ["B264801     KEG00060020261201"])
        lines = self.call("GET", "/exports/distributor", query={"date": "2026-11-27"})["lines"]
        self.assertEqual(lines, ["B264602     CAN00150020261127"])
        self.call("GET", "/exports/distributor", query={"date": "27/11/2026"}, expect=400)

    def test_unknown_path_and_wrong_method(self):
        self.assertEqual(self.call("GET", "/tanks", expect=404)["error"]["code"], "no_route")
        self.assertEqual(self.call("DELETE", "/batches", expect=405)["error"]["code"], "method_not_allowed")
EOF

cat > tests/test_batches.py <<'EOF'
import unittest

from brewery import batches
from brewery.errors import Conflict, NotFound, ValidationError
from tests.helpers import DAY, load_season, make_service


class BatchTableTest(unittest.TestCase):
    def setUp(self):
        self.conn = make_service(self).conn

    def insert(self, code="B264901", status=batches.FERMENTING):
        return batches.insert(self.conn, code, "pale", "K1", DAY, 2000, 1, status)

    def test_insert_and_read_back(self):
        made = self.insert()
        self.assertEqual(batches.by_code(self.conn, "B264901"), made)
        self.assertEqual((made.brewed_on, made.status), (DAY, "FERMENTING"))

    def test_unknown_code(self):
        with self.assertRaises(NotFound):
            batches.by_code(self.conn, "B264901")

    def test_list_in_the_order_started(self):
        self.insert("B264902")
        self.insert("B264901")
        self.assertEqual([batch.code for batch in batches.list_all(self.conn)], ["B264902", "B264901"])

    def test_list_by_status(self):
        self.insert("B264901")
        self.insert("B264902", batches.CONDITIONING)
        self.assertEqual([batch.code for batch in batches.list_all(self.conn, batches.CONDITIONING)], ["B264902"])

    def test_move_on(self):
        moved = batches.move(self.conn, self.insert(), batches.CONDITIONING)
        self.assertEqual(moved.status, "CONDITIONING")
        self.assertEqual(batches.move(self.conn, moved, batches.PACKAGED).status, "PACKAGED")

    def test_cannot_skip_or_go_back(self):
        batch = self.insert()
        with self.assertRaises(Conflict):
            batches.move(self.conn, batch, batches.PACKAGED)
        dumped = batches.move(self.conn, batch, batches.DUMPED)
        with self.assertRaises(Conflict):
            batches.move(self.conn, dumped, batches.FERMENTING)

    def test_unknown_status(self):
        with self.assertRaises(ValidationError):
            batches.move(self.conn, self.insert(), "BOTTLED")


class SeasonTest(unittest.TestCase):
    def test_season_loads(self):
        service = make_service(self)
        made = load_season(service)
        self.assertEqual(len(made), 6)
        self.assertEqual([batch.code for batch in service.list_batches()], list(made))
EOF

cat > tests/test_cli.py <<'EOF'
import contextlib
import io
import json
import os
import tempfile
import unittest

from brewery import cli


class CliTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.db = os.path.join(self.folder.name, "brewery.db")
        self.run_cli("init")

    def run_cli(self, *args, expect=0):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = cli.main(["--db", self.db, "--date", "2026-12-01", *args])
        self.assertEqual(code, expect, err.getvalue())
        return json.loads(out.getvalue()) if code == 0 else err.getvalue()

    def test_init_twice_adds_nothing(self):
        self.assertEqual(self.run_cli("init"), {"recipes": 0})

    def test_brew_and_show(self):
        batch = self.run_cli("brew", "pale", "K1", "2000")
        self.assertEqual((batch["code"], batch["brewhouse"]), ("B264901", "K1"))
        shown = self.run_cli("show", batch["code"])
        self.assertEqual((shown["id"], shown["gravity"]["readings"]), (batch["id"], 0))

    def test_label(self):
        batch = self.run_cli("brew", "stout", "K1", "2000")
        self.assertIn("Brewed week 49/2026", self.run_cli("label", batch["code"])["lines"])

    def test_unknown_batch(self):
        self.assertIn("no batch B264999", self.run_cli("show", "B264999", expect=2))

    def test_package_and_export(self):
        batch = self.run_cli("brew", "pale", "K1", "2000")
        self.assertEqual(self.run_cli("package", batch["code"], "KEG", "600")["litres"], 600)
        self.assertEqual(len(self.run_cli("export")["lines"]), 1)

    def test_report(self):
        self.run_cli("brew", "pale", "K1", "2000")
        self.run_cli("brew", "lager", "K2", "1800")
        report = self.run_cli("report")
        self.assertEqual([row["brewhouse"] for row in report["brewhouses"]], ["K1", "K2"])
        self.assertEqual(report["statuses"]["FERMENTING"], 2)
EOF

cat > tests/test_codes.py <<'EOF'
import datetime
import unittest

from brewery import codes
from brewery.errors import Conflict, ValidationError
from tests.helpers import DAY, make_service


class FormatTest(unittest.TestCase):
    def test_format(self):
        self.assertEqual(codes.format_code(2026, 49, 7), "B264907")

    def test_format_pads_week_and_number(self):
        self.assertEqual(codes.format_code(2027, 3, 1), "B270301")

    def test_parse(self):
        self.assertEqual(codes.parse_code("B264907"), codes.BatchCode(2026, 49, 7))

    def test_parse_gives_back_what_format_took(self):
        parsed = codes.parse_code(codes.format_code(2026, 5, 12))
        self.assertEqual((parsed.year, parsed.week, parsed.number), (2026, 5, 12))

    def test_parse_refuses_other_shapes(self):
        for bad in ("", "B26490", "B2649071", "b264907", "X264907", "B26-49-07", " B264907", None, 264907):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                codes.parse_code(bad)

    def test_parse_refuses_weeks_that_do_not_exist(self):
        for bad in ("B260001", "B265401", "B275301"):
            with self.assertRaises(ValidationError, msg=bad):
                codes.parse_code(bad)


class BrewWeekTest(unittest.TestCase):
    def test_brew_week(self):
        self.assertEqual(codes.brew_week(DAY), (2026, 49))

    def test_new_year_can_belong_to_the_old_years_last_week(self):
        self.assertEqual(codes.brew_week(datetime.date(2027, 1, 1)), (2026, 53))

    def test_week_label(self):
        self.assertEqual(codes.week_label(2026, 5), "2026-W05")


class NextCodeTest(unittest.TestCase):
    def setUp(self):
        self.conn = make_service(self).conn

    def test_first_code_of_a_week(self):
        self.assertEqual(codes.next_code(self.conn, DAY), "B264901")

    def test_codes_count_up_within_a_week(self):
        days = (DAY, DAY, DAY + datetime.timedelta(days=3))
        self.assertEqual([codes.next_code(self.conn, day) for day in days], ["B264901", "B264902", "B264903"])

    def test_number_starts_again_each_week(self):
        codes.next_code(self.conn, DAY)
        codes.next_code(self.conn, DAY)
        self.assertEqual(codes.next_code(self.conn, DAY + datetime.timedelta(days=7)), "B265001")
        self.assertEqual(codes.next_code(self.conn, DAY), "B264903")

    def test_a_week_can_fill_up(self):
        codes.next_code(self.conn, DAY)
        self.conn.execute("UPDATE counters SET value = ?", (codes.MAX_NUMBER,))
        with self.assertRaises(Conflict):
            codes.next_code(self.conn, DAY)
EOF

cat > tests/test_config.py <<'EOF'
import os
import tempfile
import unittest

from brewery import formats
from brewery.config import Settings
from brewery.errors import ValidationError


class SettingsTest(unittest.TestCase):
    def test_defaults(self):
        settings = Settings.from_env({})
        self.assertEqual((settings.db_path, settings.brewhouses, settings.max_yeast_generation),
                         ("brewery.db", ("K1", "K2"), 8))
        self.assertTrue(settings.formats_path.endswith(os.path.join("config", "formats.ini")))

    def test_environment_overrides(self):
        settings = Settings.from_env({"BREWERY_DB": "/tmp/x.db", "BREWERY_BREWHOUSES": "K1, K2 ,K3",
                                      "BREWERY_MAX_YEAST_GENERATION": "5", "BREWERY_DUTY_CENTS": "1990"})
        self.assertEqual((settings.db_path, settings.brewhouses), ("/tmp/x.db", ("K1", "K2", "K3")))
        self.assertEqual((settings.max_yeast_generation, settings.duty_cents_per_litre_of_alcohol), (5, 1990))

    def test_numbers_must_be_positive_whole_numbers(self):
        for bad in ("eight", "0", "-2", "2.5"):
            with self.assertRaises(ValidationError, msg=bad):
                Settings.from_env({"BREWERY_MAX_YEAST_GENERATION": bad})


class FormatsTest(unittest.TestCase):
    def test_the_shipped_file_loads(self):
        layouts = formats.load(Settings().formats_path)
        self.assertEqual(sorted(layouts), ["distributor_export", "keg_return"])
        self.assertEqual(layouts["keg_return"]["separator"], ";")
        self.assertEqual(layouts["distributor_export"]["batch_width"], "12")

    def test_a_missing_setting_is_reported(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "formats.ini")
            with open(path, "w", encoding="utf-8") as handle:
                handle.write("[keg_return]\nseparator = ;\n[distributor_export]\nbatch_width = 12\n")
            with self.assertRaises(ValidationError) as caught:
                formats.load(path)
        self.assertIn("serial", caught.exception.message)
EOF

cat > tests/test_exports.py <<'EOF'
import unittest

from brewery import exports
from tests.helpers import D, load_season, make_service


class DistributorExportTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        load_season(self.service)

    def test_one_line_per_run_of_the_day(self):
        self.assertEqual(self.service.distributor_export(D("2026-11-30")),
                         ["B264701     KEG00090020261130", "B264702     BTL00100020261130"])

    def test_defaults_to_today(self):
        self.assertEqual(self.service.distributor_export(), ["B264801     KEG00060020261201"])

    def test_every_line_is_29_characters(self):
        for day in ("2026-11-24", "2026-11-25", "2026-11-27", "2026-11-30"):
            for line in self.service.distributor_export(D(day)):
                self.assertEqual(len(line), 29, line)

    def test_day_without_runs(self):
        self.assertEqual(self.service.distributor_export(D("2026-11-28")), [])

    def test_widths_come_from_the_formats_file(self):
        layout = {"batch_width": "8", "format_width": "4", "litres_width": "5"}
        self.assertEqual(exports.distributor_lines(self.service.conn, D("2026-12-01"), layout),
                         ["B264801 KEG 0060020261201"])
EOF

cat > tests/test_gravity.py <<'EOF'
import unittest
from decimal import Decimal

from brewery import gravity
from brewery.errors import ValidationError
from tests.helpers import make_service


class GravityMathTest(unittest.TestCase):
    def test_abv(self):
        self.assertEqual(gravity.abv(1048, 1010), Decimal("5.0"))
        self.assertEqual(gravity.abv(1044, 1010), Decimal("4.5"))

    def test_abv_before_fermentation_is_zero(self):
        self.assertEqual(gravity.abv(1048, 1048), Decimal("0.0"))

    def test_attenuation(self):
        self.assertEqual(gravity.attenuation(1048, 1012), 75)

    def test_attenuation_of_water(self):
        self.assertEqual(gravity.attenuation(1000, 1000), 0)


class GravityReadingsTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        self.batch = self.service.start_batch("pale", "K1", 2000)

    def test_no_readings_yet(self):
        self.assertEqual(self.service.gravity_summary(self.batch.code),
                         {"readings": 0, "original": None, "latest": None, "abv": None, "attenuation": None})

    def test_summary_uses_first_and_latest(self):
        for reading in (1048, 1030, 1012):
            summary = self.service.record_gravity(self.batch.code, reading)
        self.assertEqual(summary, {"readings": 3, "original": 1048, "latest": 1012, "abv": "4.7", "attenuation": 75})

    def test_gravity_must_be_in_range(self):
        for bad in (989, 1151, 1.048, "1048", True, None):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                self.service.record_gravity(self.batch.code, bad)

    def test_readings_are_kept_in_order(self):
        self.service.record_gravity(self.batch.code, 1048)
        self.service.record_gravity(self.batch.code, 1020)
        taken = gravity.readings(self.service.conn, self.batch)
        self.assertEqual([reading.gravity for reading in taken], [1048, 1020])
EOF

cat > tests/test_kegs.py <<'EOF'
import unittest

from brewery import kegs
from brewery.errors import Conflict, NotFound, ValidationError
from tests.helpers import D, load_season, make_service


class KegTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_register(self):
        keg = self.service.register_keg("KEG-0153", 30)
        self.assertEqual((keg.serial, keg.size_litres, keg.status, keg.batch_code), ("KEG-0153", 30, "EMPTY", None))

    def test_serial_must_look_right(self):
        for bad in ("KEG-153", "keg-0153", "0153", None):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                self.service.register_keg(bad, 30)

    def test_size_must_be_one_we_own(self):
        with self.assertRaises(ValidationError):
            self.service.register_keg("KEG-0153", 40)

    def test_serials_are_unique(self):
        with self.assertRaises(Conflict):
            self.service.register_keg("KEG-0101", 50)

    def test_unknown_keg(self):
        with self.assertRaises(NotFound):
            self.service.get_keg("KEG-9999")

    def test_a_keg_goes_out_once(self):
        batch = self.service.start_batch("pale", "K1", 2000)
        self.service.ship_keg("KEG-0101", batch.code, "The Heron")
        with self.assertRaises(Conflict):
            self.service.ship_keg("KEG-0101", batch.code, "Quay Street Taps")

    def test_kegs_out_with_a_batch(self):
        first = self.service.start_batch("pale", "K1", 2000)
        second = self.service.start_batch("stout", "K1", 2000)
        self.service.ship_keg("KEG-0102", first.code, "The Heron")
        self.service.ship_keg("KEG-0101", first.code, "Quay Street Taps")
        self.service.ship_keg("KEG-0103", second.code, "The Heron")
        found = kegs.out_with(self.service.conn, [first.code])
        self.assertEqual([keg.serial for keg in found], ["KEG-0101", "KEG-0102"])
        self.assertEqual(kegs.out_with(self.service.conn, []), [])


class KegReturnsTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        load_season(self.service)
        self.service.ship_keg("KEG-0101", "B264601", "The Heron")
        self.service.ship_keg("KEG-0102", "B264701", "Quay Street Taps")

    def test_returned_kegs_are_booked_in(self):
        result = self.service.import_keg_returns(["KEG-0101;B264601;2026-12-01", "KEG-0102;B264701;2026-12-01"])
        self.assertEqual(result, {"returned": 2, "skipped": 0})
        keg = self.service.get_keg("KEG-0101")
        self.assertEqual((keg.status, keg.batch_code, keg.customer, keg.returned_on),
                         ("EMPTY", None, None, D("2026-12-01")))

    def test_comments_and_blank_lines_are_ignored(self):
        result = self.service.import_keg_returns(["# dock scanner 2", "", "  KEG-0101;B264601;2026-12-01  "])
        self.assertEqual(result, {"returned": 1, "skipped": 0})

    def test_misread_lines_are_skipped(self):
        lines = ["KEG-01O1;B264601;2026-12-01", "KEG-0101;B264601", "KEG-0101;B264601;01/12/2026",
                 "KEG-0101,B264601,2026-12-01", "KEG-0102;B264701;2026-12-01"]
        self.assertEqual(self.service.import_keg_returns(lines), {"returned": 1, "skipped": 4})
        self.assertEqual(self.service.get_keg("KEG-0101").status, "OUT")

    def test_collar_must_match_what_was_shipped(self):
        self.assertEqual(self.service.import_keg_returns(["KEG-0101;B264701;2026-12-01"]),
                         {"returned": 0, "skipped": 1})

    def test_keg_that_is_not_out_is_skipped(self):
        lines = ["KEG-0103;B264601;2026-12-01", "KEG-9999;B264601;2026-12-01"]
        self.assertEqual(self.service.import_keg_returns(lines), {"returned": 0, "skipped": 2})

    def test_a_returned_keg_can_go_out_again(self):
        self.service.import_keg_returns(["KEG-0101;B264601;2026-12-01"])
        self.assertEqual(self.service.ship_keg("KEG-0101", "B264801", "The Heron").batch_code, "B264801")

    def test_layout_comes_from_the_formats_file(self):
        layout = {**self.service.layouts["keg_return"], "separator": "|"}
        result = kegs.import_returns(self.service.conn, ["KEG-0101|B264601|2026-12-01"], layout)
        self.assertEqual(result, {"returned": 1, "skipped": 0})
EOF

cat > tests/test_labels.py <<'EOF'
import unittest

from brewery import labels, recipes
from tests.helpers import D, make_service


class LabelTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_label_text(self):
        batch = self.service.start_batch("pale", "K1", 2000)
        self.assertEqual(self.service.label(batch.code), {"batch": "B264901", "lines": [
            "MARROWFEN PALE",
            "Pale ale, 4.5% ABV",
            "Batch B264901",
            "Brewed week 49/2026",
            "Best before 2027-03-31",
        ]})

    def test_best_before_uses_the_recipes_shelf_life(self):
        batch = self.service.start_batch("saison", "K1", 1200)
        recipe = recipes.get(self.service.conn, "saison")
        self.assertEqual(labels.best_before(batch, recipe), D("2027-07-29"))

    def test_each_batch_gets_its_own_code_on_the_label(self):
        self.service.start_batch("pale", "K1", 2000)
        second = self.service.start_batch("stout", "K1", 2000)
        self.assertIn("Batch B264902", self.service.label(second.code)["lines"])
EOF

cat > tests/test_malt.py <<'EOF'
import datetime
import unittest

from brewery import malt
from brewery.clock import FixedClock
from brewery.errors import Conflict, ValidationError
from tests.helpers import D, make_service


class MaltLotTest(unittest.TestCase):
    def test_kilned_week(self):
        self.assertEqual(malt.kilned_week("M264507"), (2026, 45))
        self.assertEqual(malt.kilned_week("H270112"), (2027, 1))

    def test_use_by_is_26_weeks_after_the_kilning_week(self):
        self.assertEqual(malt.use_by("M264507"), D("2027-05-03"))

    def test_lot_must_look_right(self):
        for bad in ("", "M26450", "M2645071", "m264507", "264507", "M26-45-07", None, 264507):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                malt.kilned_week(bad)

    def test_lot_must_name_a_real_week(self):
        for bad in ("M260007", "M265407"):
            with self.assertRaises(ValidationError, msg=bad):
                malt.kilned_week(bad)


class MaltDeliveryTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_record_delivery(self):
        delivery = self.service.record_malt_delivery("M264507", " Maris Otter ", 750)
        self.assertEqual((delivery.lot, delivery.malt, delivery.kg, delivery.received_on),
                         ("M264507", "Maris Otter", 750, self.service.clock.today()))

    def test_old_malt_is_turned_away(self):
        self.service.clock = FixedClock(datetime.date(2027, 5, 4))
        with self.assertRaises(Conflict):
            self.service.record_malt_delivery("M264507", "Maris Otter", 750)

    def test_malt_is_accepted_on_its_last_day(self):
        self.service.clock = FixedClock(datetime.date(2027, 5, 3))
        self.assertEqual(self.service.record_malt_delivery("M264507", "Maris Otter", 750).kg, 750)

    def test_kg_and_malt_are_checked(self):
        for name, kg in (("", 750), (None, 750), ("Maris Otter", 0), ("Maris Otter", "750"), ("Maris Otter", 1.5)):
            with self.assertRaises(ValidationError, msg=repr((name, kg))):
                self.service.record_malt_delivery("M264507", name, kg)

    def test_lot_summary_adds_up_deliveries(self):
        self.service.record_malt_delivery("M264507", "Maris Otter", 750)
        self.service.record_malt_delivery("M264507", "Maris Otter", 250)
        self.service.record_malt_delivery("M264611", "Crystal 150", 100)
        self.assertEqual(self.service.malt_lot("M264507"),
                         {"lot": "M264507", "kilned_week": "2026-W45", "use_by": "2027-05-03", "deliveries": 2,
                          "kg_received": 1000})
EOF

cat > tests/test_packaging.py <<'EOF'
import datetime
import unittest

from brewery import packaging
from brewery.clock import FixedClock
from brewery.errors import Conflict, NotFound, ValidationError
from tests.helpers import DAY, make_service


class PackagingTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        self.batch = self.service.start_batch("pale", "K1", 2000)

    def test_record_a_run(self):
        run = self.service.package(self.batch.code, "KEG", 600)
        self.assertEqual((run.batch_code, run.format, run.litres, run.packaged_on), (self.batch.code, "KEG", 600, DAY))

    def test_format_must_be_known(self):
        with self.assertRaises(ValidationError) as caught:
            self.service.package(self.batch.code, "CASK", 600)
        self.assertEqual(caught.exception.field, "format")

    def test_litres_must_be_positive(self):
        for bad in (0, -1, 12.5, "600", True):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                self.service.package(self.batch.code, "KEG", bad)

    def test_cannot_package_more_than_was_brewed(self):
        self.service.package(self.batch.code, "KEG", 1500)
        with self.assertRaises(Conflict):
            self.service.package(self.batch.code, "BTL", 501)
        self.assertEqual(self.service.package(self.batch.code, "BTL", 500).litres, 500)

    def test_dumped_batch_is_not_packaged(self):
        self.service.move_batch(self.batch.code, "DUMPED")
        with self.assertRaises(Conflict):
            self.service.package(self.batch.code, "KEG", 100)

    def test_unknown_batch(self):
        with self.assertRaises(NotFound):
            self.service.package("B264999", "KEG", 100)

    def test_runs_of_a_batch_and_of_a_day(self):
        other = self.service.start_batch("stout", "K1", 2000)
        self.service.package(self.batch.code, "KEG", 600)
        self.service.clock = FixedClock(DAY + datetime.timedelta(days=1))
        self.service.package(self.batch.code, "CAN", 300)
        self.service.package(other.code, "KEG", 400)
        self.assertEqual([run.litres for run in self.service.packaging_runs(self.batch.code)], [600, 300])
        today = packaging.runs(self.service.conn, day=self.service.clock.today())
        self.assertEqual([(run.batch_code, run.litres) for run in today], [(self.batch.code, 300), (other.code, 400)])

    def test_packaged_litres(self):
        self.service.package(self.batch.code, "KEG", 600)
        self.service.package(self.batch.code, "BTL", 250)
        self.assertEqual(packaging.packaged_litres(self.service.conn, self.batch.code), 850)
EOF

cat > tests/test_recall.py <<'EOF'
import unittest

from brewery import recall
from brewery.errors import ValidationError
from tests.helpers import load_season, make_service


class RecallTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        load_season(self.service)

    def test_batches_of_a_brew_week(self):
        found = recall.batches_in_week(self.service.conn, 2026, 47)
        self.assertEqual([batch.code for batch in found], ["B264701", "B264702"])

    def test_week_with_no_batches(self):
        self.assertEqual(recall.batches_in_week(self.service.conn, 2026, 45), [])

    def test_same_week_of_another_year(self):
        self.assertEqual(recall.batches_in_week(self.service.conn, 2025, 47), [])

    def test_week_must_exist(self):
        for year, week in ((2026, 0), (2026, 54), (2026, "47")):
            with self.assertRaises(ValidationError):
                recall.batches_in_week(self.service.conn, year, week)

    def test_recall_says_where_the_beer_went(self):
        self.service.ship_keg("KEG-0104", "B264601", "The Heron")
        self.service.ship_keg("KEG-0105", "B264602", "Marsh Lane Bottle Shop")
        self.service.ship_keg("KEG-0106", "B264701", "Quay Street Taps")
        found = self.service.recall(2026, 46)
        self.assertEqual([batch.code for batch in found["batches"]], ["B264601", "B264602"])
        self.assertEqual(found["litres_packaged"], 3400)
        self.assertEqual([(keg.serial, keg.customer) for keg in found["kegs"]],
                         [("KEG-0104", "The Heron"), ("KEG-0105", "Marsh Lane Bottle Shop")])

    def test_returned_kegs_are_not_recalled(self):
        self.service.ship_keg("KEG-0104", "B264601", "The Heron")
        self.service.import_keg_returns(["KEG-0104;B264601;2026-12-01"])
        self.assertEqual(self.service.recall(2026, 46)["kegs"], [])
EOF

cat > tests/test_reports.py <<'EOF'
import unittest

from brewery import reports
from tests.helpers import load_season, make_service


class ReportsTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_nothing_packaged(self):
        self.assertEqual(self.service.packaged_by_brew_week(), [])

    def test_packaged_by_brew_week(self):
        load_season(self.service)
        self.assertEqual(self.service.packaged_by_brew_week(), [
            {"week": "2026-W46", "litres": 3400},
            {"week": "2026-W47", "litres": 1900},
            {"week": "2026-W48", "litres": 600},
        ])

    def test_brewhouse_output_leaves_out_dumped_batches(self):
        load_season(self.service)
        self.service.move_batch("B264702", "DUMPED")
        self.assertEqual(reports.brewhouse_output(self.service.conn),
                         [{"brewhouse": "K1", "batches": 5, "litres": 9600}])

    def test_status_counts_name_every_status(self):
        load_season(self.service)
        self.service.move_batch("B264601", "CONDITIONING")
        self.assertEqual(reports.status_counts(self.service.conn),
                         {"FERMENTING": 5, "CONDITIONING": 1, "PACKAGED": 0, "DUMPED": 0})
EOF

cat > tests/test_service.py <<'EOF'
import datetime
import unittest

from brewery.clock import FixedClock
from brewery.errors import Conflict, NotFound, ValidationError
from tests.helpers import DAY, make_service


class StartBatchTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_start_batch(self):
        batch = self.service.start_batch("pale", "K1", 2000)
        self.assertEqual((batch.code, batch.recipe_id, batch.brewhouse), ("B264901", "pale", "K1"))
        self.assertEqual((batch.brewed_on, batch.volume_litres, batch.status), (DAY, 2000, "FERMENTING"))
        self.assertEqual(batch.yeast_generation, 1)

    def test_batches_of_a_week_are_numbered_in_order(self):
        made = [self.service.start_batch(recipe, "K1", 1500) for recipe in ("pale", "lager", "stout")]
        self.assertEqual([batch.code for batch in made], ["B264901", "B264902", "B264903"])

    def test_next_week_starts_again(self):
        self.service.start_batch("pale", "K1", 2000)
        self.service.clock = FixedClock(DAY + datetime.timedelta(days=7))
        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "B265001")

    def test_brewhouse_is_recorded(self):
        self.assertEqual(self.service.start_batch("lager", "K2", 1800).brewhouse, "K2")

    def test_unknown_brewhouse(self):
        with self.assertRaises(ValidationError) as caught:
            self.service.start_batch("pale", "K9", 2000)
        self.assertEqual(caught.exception.field, "brewhouse")

    def test_unknown_recipe(self):
        with self.assertRaises(NotFound):
            self.service.start_batch("porter", "K1", 2000)

    def test_volume_must_be_sensible(self):
        for bad in (0, -5, 6001, "2000", 2000.0, True, None):
            with self.assertRaises(ValidationError, msg=repr(bad)):
                self.service.start_batch("pale", "K1", bad)

    def test_a_failed_start_uses_no_number(self):
        with self.assertRaises(NotFound):
            self.service.start_batch("porter", "K1", 2000)
        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "B264901")

    def test_get_batch(self):
        made = self.service.start_batch("pale", "K1", 2000)
        self.assertEqual(self.service.get_batch(made.code), made)

    def test_list_batches_by_status(self):
        first = self.service.start_batch("pale", "K1", 2000)
        second = self.service.start_batch("stout", "K1", 2000)
        self.service.move_batch(second.code, "CONDITIONING")
        self.assertEqual([batch.code for batch in self.service.list_batches("FERMENTING")], [first.code])
        with self.assertRaises(ValidationError):
            self.service.list_batches("BOTTLED")


class LifecycleTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)
        self.batch = self.service.start_batch("pale", "K1", 2000)

    def test_move_batch(self):
        self.assertEqual(self.service.move_batch(self.batch.code, "CONDITIONING").status, "CONDITIONING")

    def test_gravity_only_while_fermenting(self):
        self.service.record_gravity(self.batch.code, 1048)
        self.service.move_batch(self.batch.code, "CONDITIONING")
        with self.assertRaises(Conflict):
            self.service.record_gravity(self.batch.code, 1010)

    def test_ship_keg(self):
        keg = self.service.ship_keg("KEG-0101", self.batch.code, " The Heron ")
        self.assertEqual((keg.status, keg.batch_code, keg.customer), ("OUT", self.batch.code, "The Heron"))

    def test_ship_needs_a_customer(self):
        for bad in ("", "  ", None):
            with self.assertRaises(ValidationError):
                self.service.ship_keg("KEG-0101", self.batch.code, bad)

    def test_dumped_beer_is_not_shipped(self):
        self.service.move_batch(self.batch.code, "DUMPED")
        with self.assertRaises(Conflict):
            self.service.ship_keg("KEG-0101", self.batch.code, "The Heron")

    def test_production_report(self):
        self.service.start_batch("lager", "K2", 1800)
        report = self.service.production_report()
        self.assertEqual(report["brewhouses"], [{"brewhouse": "K1", "batches": 1, "litres": 2000},
                                                {"brewhouse": "K2", "batches": 1, "litres": 1800}])
        self.assertEqual(report["statuses"]["FERMENTING"], 2)
EOF

cat > tests/test_tank_board.py <<'EOF'
import importlib.util
import os
import unittest

from tests.helpers import D, load_season, make_service

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "scripts", "tank_board.py")
spec = importlib.util.spec_from_file_location("tank_board", SCRIPT)
tank_board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tank_board)


class TankBoardTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_empty_brewery(self):
        self.assertEqual(tank_board.board(self.service.conn, D("2026-12-01")).splitlines(),
                         ["In tank on 2026-12-01", "Nothing in tank."])

    def test_batches_in_tank_oldest_first(self):
        load_season(self.service)
        self.service.move_batch("B264601", "CONDITIONING")
        self.service.move_batch("B264602", "DUMPED")
        lines = tank_board.board(self.service.conn, D("2026-12-01")).splitlines()
        self.assertEqual(len(lines), 6)
        self.assertEqual(lines[1].split(), ["K1", "B264601", "Marrowfen", "Pale", "CONDITIONING", "day", "21"])
        self.assertTrue(lines[-1].endswith("day 5"))
EOF

cat > tests/test_yeast.py <<'EOF'
import unittest
from dataclasses import replace

from brewery import yeast
from brewery.config import Settings
from brewery.errors import NotFound
from tests.helpers import load_season, make_service


class YeastTest(unittest.TestCase):
    def setUp(self):
        self.service = make_service(self)

    def test_fresh_culture_when_nothing_was_brewed(self):
        self.assertIsNone(yeast.latest_batch(self.service.conn, "ALE-1"))
        self.assertEqual(self.service.yeast_status("ALE-1"),
                         {"strain": "ALE-1", "latest_batch": None, "generation": None, "next_generation": 1})

    def test_latest_batch_of_a_strain(self):
        load_season(self.service)
        self.assertEqual(yeast.latest_batch(self.service.conn, "ALE-1").code, "B264801")
        self.assertEqual(yeast.latest_batch(self.service.conn, "LAG-2").code, "B264802")
        self.assertEqual(yeast.latest_batch(self.service.conn, "SAI-3").code, "B264702")

    def test_next_generation_follows_the_latest_batch(self):
        load_season(self.service)
        status = self.service.yeast_status("ALE-1")
        self.assertEqual((status["latest_batch"], status["generation"], status["next_generation"]), ("B264801", 3, 4))

    def test_dumped_batches_are_not_harvested(self):
        load_season(self.service)
        self.service.move_batch("B264801", "DUMPED")
        status = self.service.yeast_status("ALE-1")
        self.assertEqual((status["latest_batch"], status["next_generation"]), ("B264701", 3))

    def test_fresh_culture_after_the_last_generation(self):
        load_season(self.service)
        settings = replace(Settings(), max_yeast_generation=3)
        self.assertEqual(yeast.next_generation(self.service.conn, "ALE-1", settings), 1)
        self.assertEqual(yeast.next_generation(self.service.conn, "LAG-2", settings), 3)

    def test_each_batch_is_one_generation_on(self):
        made = [self.service.start_batch(recipe, "K1", 1500) for recipe in ("pale", "stout", "lager", "pale")]
        self.assertEqual([batch.yeast_generation for batch in made], [1, 2, 1, 3])

    def test_unknown_strain(self):
        with self.assertRaises(NotFound):
            self.service.yeast_status("WLP-9")
EOF

chmod +x scripts/duty_return.py scripts/tank_board.py

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "brewery production records"
