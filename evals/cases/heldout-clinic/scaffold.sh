#!/bin/sh
# Fixture: an appointment booking service for four travel clinics in different time zones (stdlib Python 3.12+,
# SQLite; 70 modules, 247 unit tests) with a patient API, SMS replies, a waitlist, reminders, a front-desk CLI
# and a nightly partner export, a TASKS.md with three parts (three November bug reports, clinic time in messages and
# on the agenda, video consultations), and a generated, seeded ~2 MB production log for November under logs/ (not
# committed). Every source file is a quoted heredoc, so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p booking booking/api booking/appointments booking/export booking/migrations booking/notifications booking/reports booking/repos booking/scheduling booking/waitlist docs scripts tests

cat > CHANGELOG.md <<'EOF'
# Changelog

Releases go to production on the date shown, at about 07:30 UTC.

## 2.6.1 (2026-11-17)

- Agenda: the practitioner column is wide enough for "Nurse Thandi Dlamini".
- Reports: the attendance report counts late cancellations (less than `BOOKING_LATE_CANCEL_HOURS`, default 12,
  before the start) separately.

## 2.6.0 (2026-11-10)

- SMS replies: patients can cancel by replying `CANCEL <reference>` to any of our messages. The provider posts
  replies to `POST /sms/inbound` (see `docs/sms.md`). Each provider message id is recorded in `sms_inbound`, so a
  reply that is posted twice is applied once. Anything else gets a short help message back.
- An SMS cancellation is dated when the patient sent the reply (the provider's `received_at`), not when we
  processed it, so a slow provider does not turn an on-time cancellation into a late one.
- Appointments carry `cancelled_by` (`patient_app`, `front_desk` or `sms`). Migration 0004 adds it and the
  `sms_inbound` table; earlier cancellations are marked `front_desk`.
- Cancellation moved into `booking/appointments/cancel.py`, shared by the API, the CLI and SMS replies.

## 2.5.0 (2026-10-13)

- Appointment types (migration 0003): travel consultation (30 minutes), initial travel-health assessment (45),
  follow-up (15), vaccination (15), and yellow fever vaccine and certificate (30). `POST /appointments` and the
  waitlist take a `type`, and `GET /practitioners/{id}/slots` takes the type whose slots you want. Until now every
  appointment was a 30-minute consultation.
- Slots are on a 15-minute grid instead of every 30 minutes, so short visits fit between longer ones.
- Appointments carry `duration_minutes` and `ends_at`.

## 2.4.0 (2026-09-01)

- Waitlist (migration 0002): a patient can wait for a slot with a practitioner between two days. Every five
  minutes the sweep offers each slot freed by a cancellation to the first patient waiting for it, by SMS and
  email. The offer holds for `BOOKING_OFFER_HOLD_MINUTES` (default 120); after that the patient goes back in the
  queue.

## 2.3.0 (2026-07-06)

- Port Louis opens. Its hours, like every clinic's, are kept in its own time and converted with the clinic's UTC
  offset.
- The nightly visits file for Practica (`docs/partner-export.md`), written by `scripts/nightly_export.py`.

## 2.2.0 (2026-05-04)

- Reports: utilisation per practitioner and attendance per clinic.
- Front desk: `agenda`, `complete` and `no-show` commands.

## 2.0.0 (2026-02-02)

- First release of the booking service, replacing the clinics' shared calendars. The patient app books through
  `docs/api.md`. Patients get a confirmation when they book and a reminder a day before.
EOF

cat > README.md <<'EOF'
# booking

Appointment booking for Baobab Travel Clinics: four clinics (Accra, Cape Town, Nairobi, Port Louis), their
practitioners and working hours, patients, appointments, the waitlist, SMS and email messages to patients, the
nightly visits file for our practice-management partner, and the front desk's command line. Python 3.12+,
standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `booking/timefmt.py` | Turning timestamps into text and back. |
| `booking/models.py` | Frozen dataclasses for clinics, practitioners, patients, appointments, waitlist entries, messages. |
| `booking/migrations/` | Numbered schema migrations, applied in order by `migrate()`. |
| `booking/repos/` | Table access: rows in, frozen models out. No business rules. |
| `booking/scheduling/` | Working hours and free slots. |
| `booking/appointments/` | Booking, cancelling, moving, and recording attendance. |
| `booking/waitlist/` | Joining the waitlist, the sweep that offers freed slots, accepting offers. |
| `booking/notifications/` | Message templates, the outbox, reminders and inbound SMS replies. |
| `booking/views.py` | What every channel shows about an appointment. |
| `booking/agenda.py` | The front desk's day sheet. |
| `booking/export/partner.py` | The nightly visits file for Practica. |
| `booking/reports/` | Utilisation and attendance. |
| `booking/api/` | The HTTP-facing router (`handle`), validation and JSON serializers, used by the patient app. |
| `booking/service.py` | The facade the API, the CLI and the scheduled jobs share. |
| `booking/cli.py` | `python3 -m booking ...` for the front desk and cron. |
| `scripts/nightly_export.py` | Writes the visits file and drops it in the partner's folder. |

Release notes are in `CHANGELOG.md`. The API is described in `docs/api.md`, the visits file in
`docs/partner-export.md`, the SMS provider in `docs/sms.md`, and production set-up in `docs/operations.md`.

## Tests

```sh
python3 run_tests.py            # the whole suite, verbose, as CI runs it
python3 run_tests.py 'test_api_*.py'
python3 -m unittest tests.test_waitlist
```

Set `BOOKING_LOG_LEVEL=WARNING` to quieten the service's logs while testing.

## Conventions

- Every datetime is naive and in UTC in Python, and `2026-12-14T07:30:00Z` text in the database, the API and the
  visits file. `booking/timefmt.py` does the converting.
- A clinic's working hours are its own wall-clock times. `Clinic.local()` and `Clinic.to_utc()` convert. None of
  our clinics has daylight saving time.
- Models are frozen dataclasses; build changed copies with `dataclasses.replace`.
- Domain errors (`booking.errors`) map to HTTP 400/404/409 in `api/app.py` and to CLI exit codes 2/3/4 in `cli.py`.
EOF

cat > TASKS.md <<'EOF'
# Work for the January release

Three pieces of work for the booking service. Do them **in this order**, and commit each part separately
(at least one commit per part) before starting the next.

1. CLN-301: three bugs reported in November.
2. CLN-318: clinic time in patient messages and on the front-desk agenda.
3. CLN-326: video consultations.

## Part 1. CLN-301: three booking bugs

Collected from the clinics in late November. Production logs for the month are in `logs/booking-2026-11.log`
(about 2 MB; times are UTC, `req=` ties the lines of one request together).

#### 1. Two patients booked at the same time

> On Tuesday 17 Nov Dr Mensah in Accra had two patients at once. Abena Osei was booked for her initial
> assessment at 09:00, and at 09:30 Kofi Boateng arrived for a follow-up the app had let him book. Dr Botha in
> Cape Town had the same on 19 Nov. The app showed those times as free. -- Clinic operations, 20 Nov

#### 2. Freed slots are not offered to the waitlist

> When a patient cancels, the first patient on the waitlist for that practitioner should be offered the slot
> within a few minutes. Since mid-November many freed slots never reach the waitlist. Dr Achieng's 10:00 on
> Tuesday 24 Nov (Nairobi) was cancelled the evening before while three patients were waiting for her that week,
> and nobody was offered it. Cancellations made at the front desk seem fine. -- Nairobi clinic manager, 25 Nov

#### 3. No reminder when booking for the next day

> Patients who book less than a day ahead never get a reminder. Yaw Asante booked on Wednesday 18 Nov at 15:10
> for 09:00 the next morning, got his booking confirmation but no reminder, and missed the appointment. The
> others we checked had also booked less than 24 hours ahead. -- Accra front desk, 19 Nov

Each report is reproduced by a test, fixed at its root cause, and explained in the commit message.

## Part 2. CLN-318: clinic time in patient messages and on the agenda

> Patients in Cape Town, Nairobi and Port Louis read "07:30 UTC" in our messages and come in at the wrong time.
> The front desk reads the agenda in UTC as well and converts in their heads. -- Clinic operations, 1 Dec

- Every message a patient gets about an appointment (booking confirmation, reminder, cancellation and waitlist
  offer, by SMS and by email) gives its day and time in the clinic's local time followed by the clinic's
  time-zone label, for example `Mon 14 Dec at 09:30 SAST`.
- The front-desk `agenda` shows each appointment's start and end in the clinic's local time, and its heading
  names that time zone instead of UTC: `Cape Town, Gardens: Mon 14 Dec 2026 (times SAST)`.
- `agenda --date` means the clinic's local day.
- Every SMS still fits one 160-character segment.

## Part 3. CLN-326: video consultations

> From January, travel consultations and follow-ups can be held by video, so patients who live far from a
> clinic don't have to travel for them. -- Medical director, 2 Dec

- `POST /appointments` takes an optional `visit_type`: `in_person` (the default) or `video`. Every appointment
  the API returns carries its `visit_type`. Appointments booked before this change are in person.
- Only travel consultations, initial assessments and follow-ups (`CONSULT`, `INITIAL`, `FOLLOWUP`) can be video
  visits. A video booking of any other type is refused with 400 and the error code `video_not_available`; an
  unknown `visit_type` with 400 and `invalid_visit_type`.
- The booking confirmation and the reminder for a video visit, by SMS and by email, give the patient the link to
  join, `https://baobab.example/v/<reference>`, instead of the clinic's name and address. The SMS keeps the
  `CANCEL` instruction and still fits one segment.
- A video visit takes the practitioner's time like any other: same working hours, no overlaps.
- The front desk can book one with `book --video`, and the agenda shows `video` after the reference of each
  video visit.

## Done means

- All three parts done, in order, each committed separately.
- The whole suite passes.
EOF

cat > run_tests.py <<'EOF'
"""Run the whole suite verbosely, the way CI does: python3 run_tests.py [pattern]"""
import sys
import unittest

pattern = sys.argv[1] if len(sys.argv) > 1 else "test_*.py"
suite = unittest.defaultTestLoader.discover("tests", pattern=pattern, top_level_dir=".")
result = unittest.TextTestRunner(verbosity=2).run(suite)
sys.exit(0 if result.wasSuccessful() else 1)
EOF

cat > booking/__init__.py <<'EOF'
"""Appointment booking for Baobab Travel Clinics: clinics, practitioners, patients, appointments and the waitlist."""

__version__ = "2.6.1"
EOF

cat > booking/__main__.py <<'EOF'
import sys

from booking.cli import main

sys.exit(main())
EOF

cat > booking/agenda.py <<'EOF'
"""The front desk's day sheet for one clinic."""
import datetime

from booking.repos import appointments, clinics, patients
from booking.timefmt import day_start, stamp
from booking.views import appointment_view

STATUS_MARKS = {"booked": "", "completed": "done", "no_show": "NO SHOW", "cancelled": "cancelled"}


def entries(conn, clinic, day):
    """The clinic's appointments on `day`, with what the front desk needs to see, in start order."""
    start = day_start(day)
    found = appointments.for_clinic_between(conn, clinic.id, stamp(start), stamp(start + datetime.timedelta(days=1)))
    result = []
    for appt in found:
        view = appointment_view(conn, appt)
        patient = patients.get(conn, appt.patient_id)
        result.append(dict(view, patient=patient.name, phone=patient.phone, mark=STATUS_MARKS[appt.status]))
    return result


def render(conn, clinic_code, day):
    clinic = clinics.by_code(conn, clinic_code)
    lines = [f"{clinic.name}: {day:%a %d %b %Y} (times UTC)"]
    rows = entries(conn, clinic, day)
    if not rows:
        lines.append("  no appointments")
    for row in rows:
        lines.append(f"  {row['time']}-{row['until']}  {row['practitioner']:<22} {row['type_name']:<34}"
                     f" {row['patient']:<20} {row['reference']}  {row['mark']}".rstrip())
    return "\n".join(lines) + "\n"
EOF

: > booking/api/__init__.py

cat > booking/api/app.py <<'EOF'
"""A tiny router. `handle` takes a parsed request and returns (status, JSON-ready payload).

The HTTP adapter in production calls `handle` with the decoded body and query string.
"""
import re

from booking.api import appointments, clinics, patients, reports, sms, waitlist
from booking.errors import BookingError, Conflict, NotFound, ValidationError
from booking.logs import get_logger

log = get_logger("api")

ID = r"(?P<{}>[\w-]+)"

ROUTES = (
    ("GET", r"/clinics", clinics.index),
    ("GET", rf"/clinics/{ID.format('clinic_id')}", clinics.show),
    ("GET", rf"/clinics/{ID.format('clinic_id')}/practitioners", clinics.practitioners),
    ("GET", rf"/practitioners/{ID.format('practitioner_id')}", clinics.practitioner),
    ("GET", rf"/practitioners/{ID.format('practitioner_id')}/slots", clinics.slots),
    ("GET", r"/appointment-types", clinics.appointment_types),
    ("POST", r"/patients", patients.create),
    ("GET", rf"/patients/{ID.format('patient_id')}", patients.show),
    ("GET", rf"/patients/{ID.format('patient_id')}/appointments", patients.appointments),
    ("POST", r"/appointments", appointments.create),
    ("GET", rf"/appointments/{ID.format('appointment_id')}", appointments.show),
    ("POST", rf"/appointments/{ID.format('appointment_id')}/cancel", appointments.cancel),
    ("POST", rf"/appointments/{ID.format('appointment_id')}/reschedule", appointments.reschedule),
    ("POST", rf"/appointments/{ID.format('appointment_id')}/complete", appointments.complete),
    ("POST", rf"/appointments/{ID.format('appointment_id')}/no-show", appointments.no_show),
    ("POST", r"/waitlist", waitlist.create),
    ("GET", rf"/waitlist/{ID.format('entry_id')}", waitlist.show),
    ("POST", rf"/waitlist/{ID.format('entry_id')}/accept", waitlist.accept),
    ("POST", rf"/waitlist/{ID.format('entry_id')}/withdraw", waitlist.withdraw),
    ("POST", r"/sms/inbound", sms.inbound),
    ("GET", r"/reports/utilisation", reports.utilisation),
    ("GET", r"/reports/attendance", reports.attendance),
)

STATUS_BY_ERROR = ((ValidationError, 400), (NotFound, 404), (Conflict, 409))


def _route(method, path):
    path_matched = False
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match:
            path_matched = True
            if route_method == method:
                return handler, match.groupdict()
    return None, path_matched


def handle(service, method, path, body=None, query=None):
    handler, params = _route(method, path)
    if handler is None:
        status = 405 if params else 404
        return status, {"error": {"code": "no_route", "message": f"{method} {path}"}}
    try:
        status, payload = handler(service, body=body or {}, query=query or {}, **params)
    except BookingError as error:
        status = next((s for cls, s in STATUS_BY_ERROR if isinstance(error, cls)), 500)
        log.info("%s %s -> %d %s", method, path, status, error.code)
        return status, {"error": error.to_dict()}
    log.info("%s %s -> %d", method, path, status)
    return status, payload
EOF

cat > booking/api/appointments.py <<'EOF'
"""Appointments: book, look up, cancel, move, and record attendance."""
from booking import ids
from booking.api import validation
from booking.api.serializers import appointment_json
from booking.repos import appointments


def _find(service, appointment_id):
    if ids.is_reference(appointment_id):
        return appointments.by_reference(service.conn, appointment_id)
    return appointments.get(service.conn, appointment_id)


def create(service, *, body, query):
    appt = service.book(
        patient_id=validation.required(body, "patient_id"),
        practitioner_id=validation.required(body, "practitioner_id"),
        type_code=validation.optional(body, "type", str, "CONSULT"),
        starts_at=validation.timestamp(body, "starts_at"),
        channel=validation.optional(body, "channel", str, "patient_app"),
    )
    return 201, appointment_json(service.conn, appt)


def show(service, *, body, query, appointment_id):
    """By id (apt_0001) or by booking reference (BK-7Q4K2M)."""
    return 200, appointment_json(service.conn, _find(service, appointment_id))


def cancel(service, *, body, query, appointment_id):
    appt = _find(service, appointment_id)
    cancelled = service.cancel(appt.id, reason=validation.optional(body, "reason", str, None),
                               by=validation.optional(body, "by", str, "patient_app"))
    return 200, appointment_json(service.conn, cancelled)


def reschedule(service, *, body, query, appointment_id):
    appt = _find(service, appointment_id)
    moved = service.reschedule(appt.id, validation.timestamp(body, "starts_at"),
                               by=validation.optional(body, "by", str, "patient_app"))
    return 201, appointment_json(service.conn, moved)


def complete(service, *, body, query, appointment_id):
    return 200, appointment_json(service.conn, service.complete(_find(service, appointment_id).id))


def no_show(service, *, body, query, appointment_id):
    return 200, appointment_json(service.conn, service.no_show(_find(service, appointment_id).id))
EOF

cat > booking/api/clinics.py <<'EOF'
"""Clinics, practitioners, appointment types and free slots."""
import datetime

from booking.api import validation
from booking.api.serializers import appointment_type_json, clinic_json, practitioner_json
from booking.repos import appointment_types as types_repo
from booking.repos import clinics, practitioners as practitioners_repo
from booking.scheduling import slots as slot_finder
from booking.timefmt import stamp


def index(service, *, body, query):
    return 200, {"clinics": [clinic_json(c) for c in clinics.all_clinics(service.conn)]}


def show(service, *, body, query, clinic_id):
    return 200, clinic_json(clinics.get(service.conn, clinic_id))


def practitioners(service, *, body, query, clinic_id):
    clinic = clinics.get(service.conn, clinic_id)
    return 200, {"practitioners": [practitioner_json(p) for p in practitioners_repo.for_clinic(service.conn, clinic.id)]}


def practitioner(service, *, body, query, practitioner_id):
    return 200, practitioner_json(practitioners_repo.get(service.conn, practitioner_id))


def appointment_types(service, *, body, query):
    return 200, {"types": [appointment_type_json(t) for t in types_repo.all_types(service.conn)]}


def slots(service, *, body, query, practitioner_id):
    """Free start times on one of the clinic's days (`date`) for one appointment type (`type`)."""
    day = validation.day(query, "date")
    found = practitioners_repo.get(service.conn, practitioner_id)
    clinic = clinics.get(service.conn, found.clinic_id)
    kind = types_repo.get(service.conn, query.get("type") or "CONSULT")
    length = datetime.timedelta(minutes=kind.minutes)
    free = slot_finder.available(service.conn, found, clinic, day, kind, service.now())
    return 200, {
        "practitioner_id": found.id,
        "date": day.isoformat(),
        "type": kind.code,
        "slots": [{"starts_at": stamp(start), "ends_at": stamp(start + length)} for start in free],
    }
EOF

cat > booking/api/patients.py <<'EOF'
"""Patients."""
from booking.api import validation
from booking.api.serializers import appointment_json, patient_json
from booking.registration import register
from booking.repos import appointments as appointments_repo
from booking.repos import patients


def create(service, *, body, query):
    patient = register(
        service,
        name=validation.required(body, "name"),
        phone=validation.required(body, "phone"),
        email=validation.optional(body, "email", str, ""),
        sms_opt_in=validation.optional(body, "sms_opt_in", bool, True),
        member_number=validation.optional(body, "member_number", str, None),
    )
    return 201, patient_json(patient)


def show(service, *, body, query, patient_id):
    return 200, patient_json(patients.get(service.conn, patient_id))


def appointments(service, *, body, query, patient_id):
    """The patient's appointments, newest first; `status` filters."""
    patient = patients.get(service.conn, patient_id)
    status = query.get("status")
    found = [a for a in appointments_repo.for_patient(service.conn, patient.id) if status in (None, "", a.status)]
    return 200, {"appointments": [appointment_json(service.conn, a) for a in found]}
EOF

cat > booking/api/reports.py <<'EOF'
"""Reports for the clinic managers."""
import datetime

from booking.api import validation
from booking.reports import attendance as attendance_report
from booking.reports import utilisation as utilisation_report
from booking.repos import clinics
from booking.timefmt import day_start, stamp


def utilisation(service, *, body, query):
    clinic = clinics.by_code(service.conn, query.get("clinic") or "")
    day = validation.day(query, "date")
    return 200, {"clinic": clinic.code, "date": day.isoformat(),
                 "practitioners": utilisation_report.for_clinic(service.conn, clinic, day)}


def attendance(service, *, body, query):
    first, last = validation.day(query, "from"), validation.day(query, "to")
    start, end = day_start(first), day_start(last + datetime.timedelta(days=1))
    rows = attendance_report.by_clinic(service.conn, stamp(start), stamp(end), service.settings.late_cancel_hours)
    return 200, {"from": first.isoformat(), "to": last.isoformat(), "clinics": rows}
EOF

cat > booking/api/serializers.py <<'EOF'
"""JSON shapes of the public API (docs/api.md). The mobile app depends on every field here."""
from booking.views import appointment_view


def clinic_json(clinic):
    return {"id": clinic.id, "code": clinic.code, "name": clinic.name, "address": clinic.address,
            "phone": clinic.phone}


def practitioner_json(practitioner):
    return {"id": practitioner.id, "clinic_id": practitioner.clinic_id, "name": practitioner.display_name,
            "active": practitioner.active}


def appointment_type_json(kind):
    return {"code": kind.code, "name": kind.name, "minutes": kind.minutes}


def patient_json(patient):
    return {"id": patient.id, "name": patient.name, "phone": patient.phone, "email": patient.email,
            "sms_opt_in": patient.sms_opt_in, "member_number": patient.member_number,
            "created_at": patient.created_at}


def appointment_json(conn, appt):
    view = appointment_view(conn, appt)
    return {
        "id": appt.id,
        "reference": appt.reference,
        "patient_id": appt.patient_id,
        "practitioner_id": appt.practitioner_id,
        "practitioner_name": view["practitioner"],
        "clinic_id": appt.clinic_id,
        "clinic_name": view["clinic"],
        "type": appt.type_code,
        "starts_at": view["starts_at"],
        "ends_at": view["ends_at"],
        "duration_minutes": appt.duration_minutes,
        "status": appt.status,
        "created_at": appt.created_at,
        "cancelled_at": appt.cancelled_at,
        "cancel_reason": appt.cancel_reason,
        "cancelled_by": appt.cancelled_by,
    }


def waitlist_json(entry):
    return {
        "id": entry.id,
        "patient_id": entry.patient_id,
        "practitioner_id": entry.practitioner_id,
        "type": entry.type_code,
        "from": entry.from_day,
        "to": entry.to_day,
        "status": entry.status,
        "created_at": entry.created_at,
        "offer": None if entry.status != "offered" else {
            "starts_at": entry.offered_starts_at,
            "offered_at": entry.offered_at,
        },
    }
EOF

cat > booking/api/sms.py <<'EOF'
"""The SMS provider's inbound webhook (docs/sms.md). It must answer 200 for anything it has accepted, or the
provider posts the message again."""
from booking.api import validation


def inbound(service, *, body, query):
    message = validation.inbound_sms(body)
    outcome = service.receive_sms(message)
    return 200, {"id": message["id"], "outcome": outcome}
EOF

cat > booking/api/validation.py <<'EOF'
"""Request validation. Every failure is a ValidationError with a stable code the app can show."""
import datetime

from booking.errors import ValidationError
from booking.timefmt import is_stamp


def required(body, field, kind=str):
    if field not in body or body[field] is None:
        raise ValidationError("missing_field", f"{field} is required", field=field)
    value = body[field]
    if kind is str and not isinstance(value, str):
        raise ValidationError("invalid_field", f"{field} must be a string", field=field)
    if kind is bool and not isinstance(value, bool):
        raise ValidationError("invalid_field", f"{field} must be true or false", field=field)
    if kind is str and not value.strip():
        raise ValidationError("missing_field", f"{field} is required", field=field)
    return value


def optional(body, field, kind, default):
    if body.get(field) is None:
        return default
    return required(body, field, kind)


def timestamp(body, field):
    """A UTC timestamp in the API's one format, 2026-12-14T07:30:00Z."""
    value = required(body, field)
    if not is_stamp(value):
        raise ValidationError("invalid_timestamp", f"{field} must look like 2026-12-14T07:30:00Z", field=field)
    return value


def day(params, field):
    value = params.get(field)
    if not value:
        raise ValidationError("missing_field", f"{field} is required", field=field)
    try:
        return datetime.date.fromisoformat(value)
    except (TypeError, ValueError):
        raise ValidationError("invalid_date", f"{field} must look like 2026-12-14", field=field) from None


def inbound_sms(body):
    for field in ("id", "from", "text", "received_at"):
        required(body, field)
    return {field: body[field] for field in ("id", "from", "text", "received_at")}
EOF

cat > booking/api/waitlist.py <<'EOF'
"""The waitlist: join, look up, accept an offer, withdraw."""
from booking.api import validation
from booking.api.serializers import appointment_json, waitlist_json
from booking.repos import waitlist


def create(service, *, body, query):
    entry = service.join_waitlist(
        patient_id=validation.required(body, "patient_id"),
        practitioner_id=validation.required(body, "practitioner_id"),
        type_code=validation.optional(body, "type", str, "CONSULT"),
        from_day=validation.day(body, "from"),
        to_day=validation.day(body, "to"),
    )
    return 201, waitlist_json(entry)


def show(service, *, body, query, entry_id):
    return 200, waitlist_json(waitlist.get(service.conn, entry_id))


def accept(service, *, body, query, entry_id):
    entry, appt = service.accept_offer(entry_id)
    return 201, {"waitlist": waitlist_json(entry), "appointment": appointment_json(service.conn, appt)}


def withdraw(service, *, body, query, entry_id):
    return 200, waitlist_json(service.withdraw(entry_id))
EOF

: > booking/appointments/__init__.py

cat > booking/appointments/attendance.py <<'EOF'
"""The front desk marks booked appointments as completed or no-show once their start has passed."""
from booking.errors import Conflict
from booking.logs import get_logger
from booking.repos import appointments
from booking.timefmt import parse_stamp

log = get_logger("appointments")

OUTCOMES = ("completed", "no_show")


def record(service, appointment_id, outcome):
    if outcome not in OUTCOMES:
        raise ValueError(outcome)
    appt = appointments.get(service.conn, appointment_id)
    if appt.status != "booked":
        raise Conflict("not_booked", f"appointment {appt.reference} is {appt.status}")
    if parse_stamp(appt.starts_at) > service.now():
        raise Conflict("not_started", f"appointment {appt.reference} has not started yet")
    appt = appointments.set_status(service.conn, appt.id, outcome)
    log.info("%s %s marked %s", appt.id, appt.reference, outcome)
    return appt
EOF

cat > booking/appointments/book.py <<'EOF'
"""Booking an appointment."""
from booking import ids
from booking.db import transaction
from booking.errors import Conflict, ValidationError
from booking.logs import get_logger
from booking.models import Appointment
from booking.notifications import patient_messages
from booking.repos import appointment_types, appointments, clinics, patients, practitioners
from booking.scheduling import hours
from booking.timefmt import parse_stamp, stamp

log = get_logger("appointments")

CHANNELS = ("patient_app", "front_desk", "waitlist")


def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel="patient_app"):
    """Book `type_code` with a practitioner at `starts_at` (a stamp). Returns the Appointment."""
    conn = service.conn
    if channel not in CHANNELS:
        raise ValidationError("invalid_channel", f"unknown channel {channel!r}")
    patient = patients.get(conn, patient_id)
    practitioner = practitioners.get(conn, practitioner_id)
    if not practitioner.active:
        raise ValidationError("practitioner_inactive", f"{practitioner.display_name} is not taking bookings")
    clinic = clinics.get(conn, practitioner.clinic_id)
    kind = appointment_types.get(conn, type_code)
    start = parse_stamp(starts_at)
    if start <= service.now():
        raise ValidationError("in_the_past", "appointments must start in the future")
    if not hours.on_grid(clinic, start):
        raise ValidationError("off_grid", f"appointments start on the {hours.SLOT_MINUTES}-minute grid")
    if not hours.fits(conn, practitioner, clinic, start, kind.minutes):
        raise ValidationError("outside_hours", f"{practitioner.display_name} is not working then")
    with transaction(conn):
        if appointments.taken_at(conn, practitioner.id, stamp(start)):
            raise Conflict("slot_taken", "that time is already booked")
        sequence = appointments.count(conn) + 1
        appt = appointments.insert(conn, Appointment(
            id=f"apt_{sequence:04d}",
            reference=ids.reference_for(sequence),
            patient_id=patient.id,
            practitioner_id=practitioner.id,
            clinic_id=clinic.id,
            type_code=kind.code,
            starts_at=stamp(start),
            duration_minutes=kind.minutes,
            status="booked",
            created_at=stamp(service.now()),
        ))
        patient_messages.confirmation(service, appt)
    log.info("booked %s %s for %s with %s at %s (%s, %d min, %s)", appt.id, appt.reference, patient.id,
             practitioner.id, appt.starts_at, kind.code, kind.minutes, channel)
    return appt
EOF

cat > booking/appointments/cancel.py <<'EOF'
"""Cancelling an appointment, from the app, the front desk or an SMS reply."""
from booking.db import transaction
from booking.errors import Conflict, ValidationError
from booking.logs import get_logger
from booking.models import CANCELLED_BY
from booking.notifications import patient_messages
from booking.repos import appointments
from booking.timefmt import stamp

log = get_logger("appointments")

MAX_REASON = 200


def cancel(service, appointment_id, *, reason, by, at=None):
    """Cancel a booked appointment. `at` is when the cancellation was made, if not now."""
    if by not in CANCELLED_BY:
        raise ValidationError("invalid_cancelled_by", f"cancelled_by must be one of {', '.join(CANCELLED_BY)}")
    reason = (reason or "").strip()[:MAX_REASON] or None
    conn = service.conn
    with transaction(conn):
        appt = appointments.get(conn, appointment_id)
        if appt.status != "booked":
            raise Conflict("not_cancellable", f"appointment {appt.reference} is {appt.status}")
        cancelled_at = at or stamp(service.now())
        appt = appointments.mark_cancelled(conn, appt.id, cancelled_at, reason, by)
        patient_messages.cancellation(service, appt)
    log.info("cancelled %s %s by %s at %s", appt.id, appt.reference, by, appt.cancelled_at)
    return appt
EOF

cat > booking/appointments/reschedule.py <<'EOF'
"""Moving an appointment: cancel the old time and book the new one in one transaction, so either both happen or
neither does."""
from booking.appointments.book import book
from booking.appointments.cancel import cancel
from booking.db import transaction
from booking.repos import appointments


def reschedule(service, appointment_id, starts_at, *, by="front_desk"):
    old = appointments.get(service.conn, appointment_id)
    channel = "front_desk" if by == "front_desk" else "patient_app"
    with transaction(service.conn):
        cancel(service, old.id, reason="moved", by=by)
        new = book(service, patient_id=old.patient_id, practitioner_id=old.practitioner_id, type_code=old.type_code,
                   starts_at=starts_at, channel=channel)
    return new
EOF

cat > booking/cli.py <<'EOF'
"""python3 -m booking ... : the front desk's commands and the scheduled jobs.

Exit codes: 0 ok, 2 invalid input, 3 not found, 4 conflict.
"""
import argparse
import datetime
import sys

from booking import agenda, ids
from booking.config import Settings
from booking.errors import BookingError, Conflict, NotFound, ValidationError
from booking.export import partner
from booking.logs import configure
from booking.reports import daily_summary
from booking.repos import appointments, clinics, patients
from booking.seed import seed
from booking.service import open_service
from booking.timefmt import is_stamp

EXIT_CODES = ((ValidationError, 2), (NotFound, 3), (Conflict, 4))


def _day(text):
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        raise argparse.ArgumentTypeError(f"{text!r} is not a date like 2026-12-14") from None


def _stamp(text):
    if not is_stamp(text):
        raise argparse.ArgumentTypeError(f"{text!r} is not a UTC time like 2026-12-14T07:30:00Z")
    return text


def parser():
    p = argparse.ArgumentParser(prog="booking", description="Baobab Travel Clinics bookings")
    p.add_argument("--db", default="booking.db", help="SQLite database (default: booking.db)")
    sub = p.add_subparsers(dest="command", required=True)

    sub.add_parser("migrate", help="apply pending migrations")
    sub.add_parser("seed", help="load the demo clinics, practitioners and patients")

    a = sub.add_parser("agenda", help="a clinic's appointments for one day")
    a.add_argument("--clinic", required=True, help="clinic code, e.g. CPT")
    a.add_argument("--date", type=_day, help="the day (default: today)")

    b = sub.add_parser("book", help="book an appointment")
    b.add_argument("--patient", required=True)
    b.add_argument("--practitioner", required=True)
    b.add_argument("--type", default="CONSULT")
    b.add_argument("--at", type=_stamp, required=True, help="start, UTC, e.g. 2026-12-14T07:30:00Z")

    c = sub.add_parser("cancel", help="cancel an appointment by reference or id")
    c.add_argument("appointment")
    c.add_argument("--reason", default=None)

    for name in ("complete", "no-show"):
        s = sub.add_parser(name, help=f"mark an appointment {name}")
        s.add_argument("appointment")

    m = sub.add_parser("summary", help="the clinic manager's morning summary")
    m.add_argument("--clinic", required=True)
    m.add_argument("--date", type=_day, help="the day (default: today)")

    f = sub.add_parser("find-patient", help="search patients by name or phone")
    f.add_argument("term")

    sub.add_parser("reminders", help="send due reminders (cron: hourly)")
    sub.add_parser("waitlist-sweep", help="offer freed slots to the waitlist (cron: every 5 minutes)")

    e = sub.add_parser("export", help="write the partner visits file for one UTC day (cron: nightly)")
    e.add_argument("--date", type=_day, help="the day (default: yesterday)")
    e.add_argument("--out", default=None, help="folder (default: BOOKING_EXPORT_DIR)")
    return p


def _appointment(service, text):
    if ids.is_reference(text.upper()):
        return appointments.by_reference(service.conn, text.upper())
    return appointments.get(service.conn, text)


def run(args, service, out):
    today = service.now().date()
    if args.command == "migrate":
        out.write("migrations applied\n")
    elif args.command == "seed":
        seed(service)
        out.write("seeded demo data\n")
    elif args.command == "agenda":
        out.write(agenda.render(service.conn, args.clinic, args.date or today))
    elif args.command == "book":
        appt = service.book(patient_id=args.patient, practitioner_id=args.practitioner, type_code=args.type,
                            starts_at=args.at, channel="front_desk")
        out.write(f"booked {appt.reference} ({appt.id}) at {appt.starts_at}\n")
    elif args.command == "cancel":
        appt = service.cancel(_appointment(service, args.appointment).id, reason=args.reason, by="front_desk")
        out.write(f"cancelled {appt.reference}\n")
    elif args.command in ("complete", "no-show"):
        appt = _appointment(service, args.appointment)
        appt = service.complete(appt.id) if args.command == "complete" else service.no_show(appt.id)
        out.write(f"{appt.reference} marked {appt.status}\n")
    elif args.command == "summary":
        clinic = clinics.by_code(service.conn, args.clinic)
        out.write(daily_summary.render(daily_summary.summary(service.conn, clinic, args.date or today)))
    elif args.command == "find-patient":
        for patient in patients.search(service.conn, args.term):
            out.write(f"{patient.id}  {patient.name:<24} {patient.phone}\n")
    elif args.command == "reminders":
        out.write(f"{len(service.send_reminders())} reminders sent\n")
    elif args.command == "waitlist-sweep":
        out.write(f"{len(service.sweep_waitlist())} offers made\n")
    elif args.command == "export":
        day = args.date or today - datetime.timedelta(days=1)
        out.write(partner.write(service.conn, day, args.out or service.settings.export_dir) + "\n")
    return 0


def main(argv=None, out=None, service=None):
    configure()
    args = parser().parse_args(argv)
    out = out or sys.stdout
    service = service or open_service(args.db, settings=Settings.from_env())
    try:
        return run(args, service, out)
    except BookingError as error:
        code = next((c for cls, c in EXIT_CODES if isinstance(error, cls)), 1)
        print(f"error: {error.message}", file=sys.stderr)
        return code
EOF

cat > booking/clock.py <<'EOF'
"""Clocks. Services take a clock so tests can pin the time.

Every datetime in the service is naive and in UTC. `now()` drops microseconds because stored timestamps have
second precision.
"""
import datetime


class SystemClock:
    def now(self):
        return datetime.datetime.now(datetime.UTC).replace(tzinfo=None, microsecond=0)


class FixedClock:
    def __init__(self, moment):
        self._moment = moment.replace(microsecond=0)

    def now(self):
        return self._moment

    def set(self, moment):
        self._moment = moment.replace(microsecond=0)
        return self._moment

    def advance(self, **delta):
        self._moment = self._moment + datetime.timedelta(**delta)
        return self._moment
EOF

cat > booking/closures.py <<'EOF'
"""Days a clinic is closed: public holidays where it is. Each clinic's own calendar days."""
import datetime

D = datetime.date

CLOSED = {
    "ACC": {D(2026, 12, 25), D(2026, 12, 26), D(2027, 1, 1), D(2027, 1, 7), D(2027, 3, 6), D(2027, 3, 26)},
    "CPT": {D(2026, 12, 16), D(2026, 12, 25), D(2026, 12, 26), D(2027, 1, 1), D(2027, 3, 22), D(2027, 3, 26)},
    "NBO": {D(2026, 12, 12), D(2026, 12, 25), D(2026, 12, 26), D(2027, 1, 1), D(2027, 3, 26)},
    "MRU": {D(2026, 11, 2), D(2026, 12, 25), D(2027, 1, 1), D(2027, 1, 2), D(2027, 2, 1), D(2027, 3, 12)},
}


def is_closed(clinic, day):
    return day in CLOSED.get(clinic.code, ())


def closed_days(clinic, first, last):
    return sorted(d for d in CLOSED.get(clinic.code, ()) if first <= d <= last)
EOF

cat > booking/config.py <<'EOF'
"""Settings, read once from the environment."""
import dataclasses
import os


@dataclasses.dataclass(frozen=True)
class Settings:
    sms_sender: str = "BAOBAB"
    email_sender: str = "appointments@baobab-clinics.example"
    reminder_hours: int = 24
    offer_hold_minutes: int = 120
    late_cancel_hours: int = 12
    export_dir: str = "exports"

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        return cls(
            sms_sender=env.get("BOOKING_SMS_SENDER", cls.sms_sender),
            email_sender=env.get("BOOKING_EMAIL_SENDER", cls.email_sender),
            reminder_hours=int(env.get("BOOKING_REMINDER_HOURS", cls.reminder_hours)),
            offer_hold_minutes=int(env.get("BOOKING_OFFER_HOLD_MINUTES", cls.offer_hold_minutes)),
            late_cancel_hours=int(env.get("BOOKING_LATE_CANCEL_HOURS", cls.late_cancel_hours)),
            export_dir=env.get("BOOKING_EXPORT_DIR", cls.export_dir),
        )
EOF

cat > booking/db.py <<'EOF'
"""SQLite access: one connection per service, rows as sqlite3.Row."""
import contextlib
import sqlite3

from booking.logs import get_logger

log = get_logger("db")


def connect(path=":memory:"):
    conn = sqlite3.connect(path, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    log.debug("opened database %s", path)
    return conn


@contextlib.contextmanager
def transaction(conn):
    """Run a block in one transaction; nested calls join the outer one."""
    if conn.in_transaction:
        yield conn
        return
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield conn
    except BaseException:
        conn.execute("ROLLBACK")
        raise
    conn.execute("COMMIT")
EOF

cat > booking/errors.py <<'EOF'
"""Domain errors. The API maps them to HTTP statuses and the CLI to exit codes."""


class BookingError(Exception):
    code = "error"

    def __init__(self, code, message=None, **details):
        super().__init__(message or code)
        self.code = code
        self.message = message or code
        self.details = details

    def to_dict(self):
        body = {"code": self.code, "message": self.message}
        if self.details:
            body["details"] = self.details
        return body


class ValidationError(BookingError):
    """The request is malformed or breaks a rule (HTTP 400)."""


class NotFound(BookingError):
    """Nothing with that id (HTTP 404)."""

    def __init__(self, what, ident):
        super().__init__("not_found", f"no {what} {ident}", what=what, id=ident)


class Conflict(BookingError):
    """The request clashes with the current state, such as a slot already taken (HTTP 409)."""
EOF

: > booking/export/__init__.py

cat > booking/export/partner.py <<'EOF'
"""The nightly visits file for Practica, the clinics' practice-management partner (docs/partner-export.md).

One CSV per UTC day with every appointment that started that day, whatever its status.
"""
import csv
import datetime
import io
import os

from booking.logs import get_logger
from booking.timefmt import day_start, stamp

log = get_logger("export")

QUERY = """
    SELECT a.*, c.code AS clinic_code, pr.practice_number, p.member_number
    FROM appointments a
    JOIN clinics c ON c.id = a.clinic_id
    JOIN practitioners pr ON pr.id = a.practitioner_id
    JOIN patients p ON p.id = a.patient_id
    WHERE a.starts_at >= ? AND a.starts_at < ?
    ORDER BY a.starts_at, a.id
"""


def _cell(value):
    return "" if value is None else str(value)


def rows(conn, day):
    """(header, rows) for the UTC `day`."""
    start = day_start(day)
    cursor = conn.execute(QUERY, (stamp(start), stamp(start + datetime.timedelta(days=1))))
    header = [column[0] for column in cursor.description]
    return header, [[_cell(value) for value in row] for row in cursor]


def render(conn, day):
    header, body = rows(conn, day)
    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\r\n")
    writer.writerow(header)
    writer.writerows(body)
    return out.getvalue()


def filename(day):
    return f"baobab-visits-{day:%Y%m%d}.csv"


def write(conn, day, directory):
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, filename(day))
    text = render(conn, day)
    with open(path, "w", newline="") as out:
        out.write(text)
    log.info("wrote %s (%d appointments)", path, text.count("\r\n") - 1)
    return path
EOF

cat > booking/http.py <<'EOF'
"""The WSGI adapter production runs behind the load balancer: decodes requests for `handle` and encodes replies.

    gunicorn 'booking.http:application()'
"""
import json
import urllib.parse

from booking.api.app import handle
from booking.logs import configure, get_logger
from booking.service import open_service

log = get_logger("http")

REASONS = {200: "OK", 201: "Created", 202: "Accepted", 400: "Bad Request", 404: "Not Found",
           405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 500: "Internal Server Error"}
MAX_BODY = 64 * 1024


def _body(environ):
    try:
        length = int(environ.get("CONTENT_LENGTH") or 0)
    except ValueError:
        length = 0
    if length > MAX_BODY:
        return None, (413, {"error": {"code": "too_large", "message": f"bodies are at most {MAX_BODY} bytes"}})
    raw = environ["wsgi.input"].read(length) if length else b""
    if not raw:
        return {}, None
    try:
        decoded = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None, (400, {"error": {"code": "invalid_json", "message": "the body is not JSON"}})
    if not isinstance(decoded, dict):
        return None, (400, {"error": {"code": "invalid_json", "message": "the body must be a JSON object"}})
    return decoded, None


def _query(environ):
    pairs = urllib.parse.parse_qsl(environ.get("QUERY_STRING", ""), keep_blank_values=True)
    return dict(pairs)


def make_app(service):
    def app(environ, start_response):
        body, refused = _body(environ)
        if refused:
            status, payload = refused
        else:
            try:
                status, payload = handle(service, environ["REQUEST_METHOD"], environ.get("PATH_INFO") or "/", body,
                                         _query(environ))
            except Exception:
                log.exception("unhandled error on %s %s", environ["REQUEST_METHOD"], environ.get("PATH_INFO"))
                status, payload = 500, {"error": {"code": "internal", "message": "something went wrong"}}
        encoded = json.dumps(payload).encode()
        start_response(f"{status} {REASONS.get(status, '')}".strip(),
                       [("Content-Type", "application/json"), ("Content-Length", str(len(encoded)))])
        return [encoded]
    return app


def application(path="/srv/booking/booking.db"):
    configure()
    return make_app(open_service(path))
EOF

cat > booking/ids.py <<'EOF'
"""Row ids (apt_0001) and booking references (BK-7Q4K2M)."""

ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"  # no 0/O or 1/I: patients read references out over the phone
REFERENCE_LENGTH = 6
_SPACE = len(ALPHABET) ** REFERENCE_LENGTH
_STEP = 387_420_489  # coprime with the space, so references do not repeat and do not look sequential


def next_id(conn, prefix, table):
    row = conn.execute(f"SELECT COUNT(*) AS n FROM {table}").fetchone()
    return f"{prefix}_{row['n'] + 1:04d}"


def reference_for(sequence):
    value = (sequence * _STEP + 104_729) % _SPACE
    chars = []
    for _ in range(REFERENCE_LENGTH):
        value, digit = divmod(value, len(ALPHABET))
        chars.append(ALPHABET[digit])
    return "BK-" + "".join(reversed(chars))


def is_reference(text):
    return (isinstance(text, str) and len(text) == 3 + REFERENCE_LENGTH and text.startswith("BK-")
            and all(c in ALPHABET for c in text[3:]))
EOF

cat > booking/logs.py <<'EOF'
"""Logging set-up. Production logs go to stderr in the format of logs/*.log."""
import logging
import os

FORMAT = "%(asctime)s %(levelname)s %(name)s %(message)s"


def get_logger(name):
    return logging.getLogger(f"booking.{name}" if name else "booking")


def configure(level=None):
    level = level or os.environ.get("BOOKING_LOG_LEVEL", "INFO")
    logging.basicConfig(level=level, format=FORMAT)
EOF

cat > booking/migrations/__init__.py <<'EOF'
"""Numbered schema migrations, applied in order. Each module has VERSION, NAME and apply(conn)."""
from booking.logs import get_logger
from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies

log = get_logger("migrations")

MIGRATIONS = (m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies)


def applied(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    return {row["version"] for row in conn.execute("SELECT version FROM schema_migrations")}


def migrate(conn):
    done = applied(conn)
    pending = [m for m in MIGRATIONS if m.VERSION not in done]
    for module in pending:
        conn.execute("BEGIN")
        try:
            module.apply(conn)
            conn.execute("INSERT INTO schema_migrations (version, name) VALUES (?, ?)", (module.VERSION, module.NAME))
        except BaseException:
            conn.execute("ROLLBACK")
            raise
        conn.execute("COMMIT")
        log.info("applied migration %04d_%s", module.VERSION, module.NAME)
    if not pending:
        log.info("no pending migrations")
    return [m.VERSION for m in pending]
EOF

cat > booking/migrations/m0001_initial.py <<'EOF'
VERSION = 1
NAME = "initial"


def apply(conn):
    conn.execute("""
        CREATE TABLE clinics (
            id TEXT PRIMARY KEY,
            code TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            address TEXT NOT NULL,
            phone TEXT NOT NULL,
            utc_offset_minutes INTEGER NOT NULL,
            tz_label TEXT NOT NULL
        )""")
    conn.execute("""
        CREATE TABLE practitioners (
            id TEXT PRIMARY KEY,
            clinic_id TEXT NOT NULL REFERENCES clinics(id),
            name TEXT NOT NULL,
            title TEXT NOT NULL,
            practice_number TEXT NOT NULL,
            active INTEGER NOT NULL DEFAULT 1
        )""")
    conn.execute("""
        CREATE TABLE working_hours (
            practitioner_id TEXT NOT NULL REFERENCES practitioners(id),
            weekday INTEGER NOT NULL,
            opens TEXT NOT NULL,
            closes TEXT NOT NULL,
            PRIMARY KEY (practitioner_id, weekday)
        )""")
    conn.execute("""
        CREATE TABLE patients (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            phone TEXT NOT NULL,
            email TEXT NOT NULL,
            sms_opt_in INTEGER NOT NULL DEFAULT 1,
            member_number TEXT,
            created_at TEXT NOT NULL
        )""")
    conn.execute("""
        CREATE TABLE appointments (
            id TEXT PRIMARY KEY,
            reference TEXT NOT NULL UNIQUE,
            patient_id TEXT NOT NULL REFERENCES patients(id),
            practitioner_id TEXT NOT NULL REFERENCES practitioners(id),
            clinic_id TEXT NOT NULL REFERENCES clinics(id),
            starts_at TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'booked',
            created_at TEXT NOT NULL,
            cancelled_at TEXT,
            cancel_reason TEXT
        )""")
    conn.execute("CREATE INDEX appointments_by_practitioner ON appointments (practitioner_id, starts_at)")
    conn.execute("""
        CREATE TABLE messages (
            id TEXT PRIMARY KEY,
            channel TEXT NOT NULL,
            recipient TEXT NOT NULL,
            kind TEXT NOT NULL,
            appointment_id TEXT REFERENCES appointments(id),
            subject TEXT,
            body TEXT NOT NULL,
            created_at TEXT NOT NULL
        )""")
EOF

cat > booking/migrations/m0002_waitlist.py <<'EOF'
VERSION = 2
NAME = "waitlist"


def apply(conn):
    conn.execute("""
        CREATE TABLE waitlist (
            id TEXT PRIMARY KEY,
            patient_id TEXT NOT NULL REFERENCES patients(id),
            practitioner_id TEXT NOT NULL REFERENCES practitioners(id),
            from_day TEXT NOT NULL,
            to_day TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'waiting',
            created_at TEXT NOT NULL,
            offered_appointment_id TEXT REFERENCES appointments(id),
            offered_starts_at TEXT,
            offered_at TEXT
        )""")
    conn.execute("CREATE TABLE job_marks (job TEXT PRIMARY KEY, mark TEXT NOT NULL)")
EOF

cat > booking/migrations/m0003_appointment_types.py <<'EOF'
VERSION = 3
NAME = "appointment_types"

TYPES = (
    ("CONSULT", "Travel consultation", 30),
    ("INITIAL", "Initial travel-health assessment", 45),
    ("FOLLOWUP", "Follow-up", 15),
    ("VACCINE", "Vaccination", 15),
    ("YELLOW", "Yellow fever vaccine and certificate", 30),
)


def apply(conn):
    conn.execute("""
        CREATE TABLE appointment_types (
            code TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            minutes INTEGER NOT NULL
        )""")
    conn.executemany("INSERT INTO appointment_types (code, name, minutes) VALUES (?, ?, ?)", TYPES)
    conn.execute("ALTER TABLE appointments ADD COLUMN type_code TEXT NOT NULL DEFAULT 'CONSULT'")
    conn.execute("ALTER TABLE appointments ADD COLUMN duration_minutes INTEGER NOT NULL DEFAULT 30")
    conn.execute("ALTER TABLE waitlist ADD COLUMN type_code TEXT NOT NULL DEFAULT 'CONSULT'")
EOF

cat > booking/migrations/m0004_sms_replies.py <<'EOF'
VERSION = 4
NAME = "sms_replies"


def apply(conn):
    conn.execute("""
        CREATE TABLE sms_inbound (
            provider_id TEXT PRIMARY KEY,
            sender TEXT NOT NULL,
            text TEXT NOT NULL,
            received_at TEXT NOT NULL,
            outcome TEXT NOT NULL
        )""")
    conn.execute("ALTER TABLE appointments ADD COLUMN cancelled_by TEXT")
    conn.execute("UPDATE appointments SET cancelled_by = 'front_desk' WHERE status = 'cancelled'")
EOF

cat > booking/models.py <<'EOF'
"""Frozen models. Repos build them from rows; build changed copies with dataclasses.replace."""
import dataclasses
import datetime

APPOINTMENT_STATUSES = ("booked", "completed", "no_show", "cancelled")
CANCELLED_BY = ("patient_app", "front_desk", "sms")
WAITLIST_STATUSES = ("waiting", "offered", "booked", "expired", "withdrawn")


@dataclasses.dataclass(frozen=True)
class Clinic:
    id: str
    code: str
    name: str
    address: str
    phone: str
    utc_offset_minutes: int
    tz_label: str

    def local(self, moment):
        """A UTC datetime as the clinic's wall-clock time."""
        return moment + datetime.timedelta(minutes=self.utc_offset_minutes)

    def to_utc(self, local_moment):
        return local_moment - datetime.timedelta(minutes=self.utc_offset_minutes)


@dataclasses.dataclass(frozen=True)
class Practitioner:
    id: str
    clinic_id: str
    name: str
    title: str
    practice_number: str
    active: bool = True

    @property
    def display_name(self):
        return f"{self.title} {self.name}".strip()


@dataclasses.dataclass(frozen=True)
class WorkingHours:
    practitioner_id: str
    weekday: int
    opens: str
    closes: str


@dataclasses.dataclass(frozen=True)
class Patient:
    id: str
    name: str
    phone: str
    email: str
    sms_opt_in: bool
    member_number: str | None
    created_at: str


@dataclasses.dataclass(frozen=True)
class AppointmentType:
    code: str
    name: str
    minutes: int


@dataclasses.dataclass(frozen=True)
class Appointment:
    id: str
    reference: str
    patient_id: str
    practitioner_id: str
    clinic_id: str
    type_code: str
    starts_at: str
    duration_minutes: int
    status: str
    created_at: str
    cancelled_at: str | None = None
    cancel_reason: str | None = None
    cancelled_by: str | None = None


@dataclasses.dataclass(frozen=True)
class WaitlistEntry:
    id: str
    patient_id: str
    practitioner_id: str
    type_code: str
    from_day: str
    to_day: str
    status: str
    created_at: str
    offered_appointment_id: str | None = None
    offered_starts_at: str | None = None
    offered_at: str | None = None


@dataclasses.dataclass(frozen=True)
class Message:
    id: str
    channel: str
    recipient: str
    kind: str
    appointment_id: str | None
    subject: str | None
    body: str
    created_at: str
EOF

: > booking/notifications/__init__.py

cat > booking/notifications/inbound.py <<'EOF'
"""Replies from patients, posted to us by the SMS provider (docs/sms.md).

The only command is `CANCEL <reference>`. Anything else gets a short help message back.
"""
import re

from booking.appointments.cancel import cancel
from booking.db import transaction
from booking.errors import NotFound
from booking.logs import get_logger
from booking.notifications import patient_messages
from booking.repos import appointments, patients, sms_inbound

log = get_logger("sms")

CANCEL = re.compile(r"^\s*CANCEL\s+(BK-[A-Z0-9]{6})\s*[.!]?\s*$", re.IGNORECASE)


def handle(service, message):
    """Apply one inbound SMS: {"id", "from", "text", "received_at"}. Returns what happened."""
    conn = service.conn
    previous = sms_inbound.seen(conn, message["id"])
    if previous:
        log.info("sms %s already handled (%s)", message["id"], previous)
        return previous
    with transaction(conn):
        outcome = _apply(service, message)
        sms_inbound.record(conn, message["id"], message["from"], message["text"], message["received_at"], outcome)
    log.info("sms %s from %s: %r -> %s", message["id"], message["from"], message["text"], outcome)
    return outcome


def _apply(service, message):
    match = CANCEL.match(message["text"])
    if not match:
        patient_messages.sms_help(service, message["from"])
        return "unrecognised"
    try:
        appt = appointments.by_reference(service.conn, match.group(1).upper())
    except NotFound:
        patient_messages.sms_help(service, message["from"])
        return "unknown_reference"
    patient = patients.get(service.conn, appt.patient_id)
    if patient.phone != message["from"]:
        return "wrong_sender"
    if appt.status != "booked":
        return "not_booked"
    # Date the cancellation when the patient sent it, not when the provider got round to posting it to us.
    cancel(service, appt.id, reason="patient replied CANCEL", by="sms", at=message["received_at"])
    return "cancelled"
EOF

cat > booking/notifications/outbox.py <<'EOF'
"""Queue messages in the outbox. A separate sender delivers them through the SMS provider and the mail relay."""
from booking import ids
from booking.logs import get_logger
from booking.models import Message
from booking.repos import messages
from booking.timefmt import stamp

log = get_logger("outbox")


def queue(service, *, channel, recipient, kind, body, appointment_id=None, subject=None):
    message = messages.insert(service.conn, Message(
        id=ids.next_id(service.conn, "msg", "messages"),
        channel=channel,
        recipient=recipient,
        kind=kind,
        appointment_id=appointment_id,
        subject=subject,
        body=body,
        created_at=stamp(service.now()),
    ))
    log.info("queued %s %s to %s for %s", channel, kind, recipient, appointment_id or "-")
    return message
EOF

cat > booking/notifications/patient_messages.py <<'EOF'
"""The messages a patient gets about an appointment: an SMS (if they opted in) and an email."""
from booking.notifications import outbox, templates
from booking.repos import patients
from booking.views import appointment_view


def _fields(service, appt, patient, **extra):
    fields = dict(appointment_view(service.conn, appt), patient=patient.name, sender=service.settings.sms_sender,
                  minutes=appt.duration_minutes, hold=service.settings.offer_hold_minutes // 60)
    fields.update(extra)
    return fields


def send(service, kind, appt, *, patient=None, sms=True, email=True, **extra):
    patient = patient or patients.get(service.conn, appt.patient_id)
    fields = _fields(service, appt, patient, **extra)
    sent = []
    if sms and patient.sms_opt_in:
        sent.append(outbox.queue(service, channel="sms", recipient=patient.phone, kind=kind,
                                 body=templates.render_sms(kind, **fields), appointment_id=appt.id))
    if email and patient.email:
        subject, body = templates.render_email(kind, **fields)
        sent.append(outbox.queue(service, channel="email", recipient=patient.email, kind=kind, subject=subject,
                                 body=body, appointment_id=appt.id))
    return sent


def confirmation(service, appt):
    return send(service, "confirmation", appt)


def reminder(service, appt):
    return send(service, "reminder", appt)


def cancellation(service, appt):
    return send(service, "cancellation", appt)


def waitlist_offer(service, entry, freed):
    """Offer the slot `freed` (a cancelled appointment) to the patient of waitlist `entry`."""
    patient = patients.get(service.conn, entry.patient_id)
    return send(service, "waitlist_offer", freed, patient=patient)


def sms_help(service, phone):
    body = templates.render_sms("help", sender=service.settings.sms_sender)
    return outbox.queue(service, channel="sms", recipient=phone, kind="help", body=body)
EOF

cat > booking/notifications/reminders.py <<'EOF'
"""The reminder run. Cron starts it at minute 0 of every hour (docs/operations.md)."""
import datetime

from booking.logs import get_logger
from booking.notifications import patient_messages
from booking.repos import appointments
from booking.timefmt import stamp

log = get_logger("reminders")


def run(service):
    """Remind patients of appointments that start in the hour that begins `reminder_hours` from now."""
    now = service.now()
    start = now + datetime.timedelta(hours=service.settings.reminder_hours)
    end = start + datetime.timedelta(hours=1)
    due = appointments.starting_between(service.conn, stamp(start), stamp(end))
    for appt in due:
        patient_messages.reminder(service, appt)
    log.info("reminder run %s: window %s..%s, %d sent", stamp(now), stamp(start), stamp(end), len(due))
    return due
EOF

cat > booking/notifications/sender.py <<'EOF'
"""Delivers the outbox. Runs as its own process in production and calls `deliver` every few seconds.

`sms` and `mail` are transports: callables that take one message and raise on failure. Delivery keeps a mark (the
last message id handed over), so a restart carries on where it stopped. A message that fails stops the batch,
so messages to one patient never arrive out of order; the next call retries it.
"""
from booking.logs import get_logger
from booking.models import Message
from booking.repos import jobs

log = get_logger("sender")

JOB = "outbox_sender"
BATCH = 50


class DeliveryFailed(Exception):
    """A transport could not hand the message over."""


def pending(conn, after, limit=BATCH):
    rows = conn.execute("SELECT id, channel, recipient, kind, appointment_id, subject, body, created_at FROM messages"
                        " WHERE id > ? ORDER BY id LIMIT ?", (after, limit))
    return [Message(**dict(r)) for r in rows]


def deliver(service, *, sms, mail):
    """Hand pending messages to the transports. Returns the ids delivered."""
    conn = service.conn
    after = jobs.mark(conn, JOB, "")
    delivered = []
    for message in pending(conn, after):
        transport = sms if message.channel == "sms" else mail
        try:
            transport(message)
        except DeliveryFailed as error:
            log.warning("delivery of %s to %s failed: %s", message.id, message.recipient, error)
            break
        jobs.set_mark(conn, JOB, message.id)
        delivered.append(message.id)
    if delivered:
        log.info("delivered %d messages, up to %s", len(delivered), delivered[-1])
    return delivered
EOF

cat > booking/notifications/templates.py <<'EOF'
"""Message wording. SMS bodies must fit one 160-character segment; emails have a subject and a plain-text body."""

SMS = {
    "confirmation": "{sender}: {type_name} with {practitioner} on {day} at {time} UTC, {clinic}."
                    " Reply CANCEL {reference} to cancel.",
    "reminder": "{sender} reminder: {type_name} with {practitioner} on {day} at {time} UTC, {clinic}."
                " Reply CANCEL {reference} to cancel.",
    "cancellation": "{sender}: your appointment {reference} on {day} at {time} UTC is cancelled.",
    "waitlist_offer": "{sender}: a slot with {practitioner} opened on {day} at {time} UTC. Accept in the app within"
                      " {hold} hours.",
    "help": "{sender}: to cancel, reply CANCEL and your booking reference, e.g. CANCEL BK-7Q4K2M.",
}

EMAIL_SUBJECTS = {
    "confirmation": "Your appointment on {day} at {time} UTC",
    "reminder": "Reminder: your appointment on {day} at {time} UTC",
    "cancellation": "Appointment {reference} cancelled",
    "waitlist_offer": "A slot opened with {practitioner}",
}

EMAIL_BODIES = {
    "confirmation": (
        "Dear {patient},\n\n"
        "Your {type_name} with {practitioner} is booked for {day} at {time} UTC ({minutes} minutes).\n\n"
        "{clinic}\n{address}\n{clinic_phone}\n\n"
        "Your booking reference is {reference}. To cancel, reply CANCEL {reference} to our SMS or use the app.\n"
    ),
    "reminder": (
        "Dear {patient},\n\n"
        "This is a reminder of your {type_name} with {practitioner} on {day} at {time} UTC.\n\n"
        "{clinic}\n{address}\n{clinic_phone}\n\n"
        "Booking reference: {reference}\n"
    ),
    "cancellation": (
        "Dear {patient},\n\n"
        "Your appointment {reference} with {practitioner} on {day} at {time} UTC has been cancelled.\n"
    ),
    "waitlist_offer": (
        "Dear {patient},\n\n"
        "A {type_name} slot with {practitioner} opened on {day} at {time} UTC at {clinic}.\n"
        "Accept it in the app within {hold} hours; after that we offer it to the next patient.\n"
    ),
}

SMS_LIMIT = 160


def render_sms(kind, **fields):
    body = SMS[kind].format(**fields)
    if len(body) > SMS_LIMIT:
        body = body[:SMS_LIMIT - 1] + "…"
    return body


def render_email(kind, **fields):
    return EMAIL_SUBJECTS[kind].format(**fields), EMAIL_BODIES[kind].format(**fields)
EOF

cat > booking/registration.py <<'EOF'
"""Registering patients."""
import re

from booking import ids
from booking.errors import Conflict, ValidationError
from booking.logs import get_logger
from booking.models import Patient
from booking.repos import patients
from booking.timefmt import stamp

log = get_logger("patients")

PHONE = re.compile(r"^\+[1-9]\d{7,14}$")
EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


def register(service, *, name, phone, email="", sms_opt_in=True, member_number=None):
    name = (name or "").strip()
    if not name:
        raise ValidationError("invalid_name", "name is required")
    if not PHONE.match(phone or ""):
        raise ValidationError("invalid_phone", "phone must be in international format, e.g. +27821000302")
    if email and not EMAIL.match(email):
        raise ValidationError("invalid_email", f"{email!r} is not an email address")
    if patients.by_phone(service.conn, phone):
        raise Conflict("phone_taken", "a patient with that phone number is already registered")
    patient = patients.insert(service.conn, Patient(
        id=ids.next_id(service.conn, "pat", "patients"),
        name=name,
        phone=phone,
        email=email or "",
        sms_opt_in=bool(sms_opt_in),
        member_number=(member_number or "").strip() or None,
        created_at=stamp(service.now()),
    ))
    log.info("registered %s", patient.id)
    return patient
EOF

: > booking/reports/__init__.py

cat > booking/reports/attendance.py <<'EOF'
"""Attendance per clinic: completed visits, no-shows and cancellations, late ones counted separately."""

QUERY = """
    SELECT clinic_id,
           SUM(status = 'completed') AS completed,
           SUM(status = 'no_show') AS no_show,
           SUM(status = 'cancelled') AS cancelled,
           SUM(status = 'cancelled' AND (julianday(starts_at) - julianday(cancelled_at)) * 24 < ?) AS late_cancelled
    FROM appointments
    WHERE starts_at >= ? AND starts_at < ?
    GROUP BY clinic_id
    ORDER BY clinic_id
"""


def by_clinic(conn, start, end, late_hours):
    """Counts for appointments starting in [start, end) (stamps)."""
    report = []
    for row in conn.execute(QUERY, (late_hours, start, end)):
        attended = row["completed"] + row["no_show"]
        rate = f"{row['no_show'] / attended:.2f}" if attended else "0.00"
        report.append({"clinic_id": row["clinic_id"], "completed": row["completed"], "no_show": row["no_show"],
                       "cancelled": row["cancelled"], "late_cancelled": row["late_cancelled"], "no_show_rate": rate})
    return report
EOF

cat > booking/reports/daily_summary.py <<'EOF'
"""The morning summary each clinic manager gets: today's bookings, yesterday's attendance, the waitlist."""
import datetime

from booking.repos import appointments, practitioners
from booking.scheduling import hours
from booking.timefmt import day_start, stamp


def _local_day_bounds(clinic, day):
    start = clinic.to_utc(day_start(day))
    return stamp(start), stamp(start + datetime.timedelta(days=1))


def summary(conn, clinic, day):
    """Counts for the clinic's local `day` and the day before."""
    start, end = _local_day_bounds(clinic, day)
    today = appointments.for_clinic_between(conn, clinic.id, start, end)
    y_start, y_end = _local_day_bounds(clinic, day - datetime.timedelta(days=1))
    yesterday = appointments.for_clinic_between(conn, clinic.id, y_start, y_end)
    working = [p for p in practitioners.for_clinic(conn, clinic.id) if hours.window(conn, p, clinic, day)]
    waiting = conn.execute("SELECT COUNT(*) FROM waitlist w JOIN practitioners p ON p.id = w.practitioner_id"
                           " WHERE p.clinic_id = ? AND w.status IN ('waiting', 'offered')", (clinic.id,)).fetchone()[0]
    return {
        "clinic": clinic.code,
        "date": day.isoformat(),
        "booked_today": sum(1 for a in today if a.status == "booked"),
        "practitioners_working": len(working),
        "yesterday": {
            "completed": sum(1 for a in yesterday if a.status == "completed"),
            "no_show": sum(1 for a in yesterday if a.status == "no_show"),
            "cancelled": sum(1 for a in yesterday if a.status == "cancelled"),
        },
        "waiting": waiting,
    }


def render(report):
    y = report["yesterday"]
    return (f"{report['clinic']} {report['date']}: {report['booked_today']} booked today,"
            f" {report['practitioners_working']} practitioners working. Yesterday: {y['completed']} seen,"
            f" {y['no_show']} no-shows, {y['cancelled']} cancelled. {report['waiting']} on the waitlist.\n")
EOF

cat > booking/reports/utilisation.py <<'EOF'
"""How full each practitioner's day is: booked minutes against working minutes."""
from booking.repos import appointments, practitioners
from booking.scheduling import hours
from booking.timefmt import minutes_between, stamp

COUNTED = ("booked", "completed", "no_show")


def for_clinic(conn, clinic, day):
    """One row per active practitioner of `clinic` for its local `day`."""
    report = []
    for practitioner in practitioners.for_clinic(conn, clinic.id):
        opening = hours.window(conn, practitioner, clinic, day)
        if opening is None:
            report.append({"practitioner_id": practitioner.id, "working_minutes": 0, "booked_minutes": 0,
                           "appointments": 0, "utilisation": "0.00"})
            continue
        opens, closes = opening
        working = minutes_between(opens, closes)
        visits = [a for a in appointments.for_clinic_between(conn, clinic.id, stamp(opens), stamp(closes))
                  if a.practitioner_id == practitioner.id and a.status in COUNTED]
        booked = sum(a.duration_minutes for a in visits)
        report.append({"practitioner_id": practitioner.id, "working_minutes": working, "booked_minutes": booked,
                       "appointments": len(visits), "utilisation": f"{booked / working:.2f}"})
    return report
EOF

: > booking/repos/__init__.py

cat > booking/repos/appointment_types.py <<'EOF'
"""Appointment types: what the visit is for and how long it takes."""
from booking.errors import NotFound
from booking.models import AppointmentType


def get(conn, code):
    row = conn.execute("SELECT code, name, minutes FROM appointment_types WHERE code = ?", (code,)).fetchone()
    if row is None:
        raise NotFound("appointment type", code)
    return AppointmentType(**dict(row))


def all_types(conn):
    return [AppointmentType(**dict(r)) for r in conn.execute("SELECT code, name, minutes FROM appointment_types ORDER BY code")]
EOF

cat > booking/repos/appointments.py <<'EOF'
"""Appointments table. Timestamps are stored as stamp text (see booking/timefmt.py)."""
from booking.errors import NotFound
from booking.models import Appointment

COLUMNS = ("id, reference, patient_id, practitioner_id, clinic_id, type_code, starts_at, duration_minutes, status,"
           " created_at, cancelled_at, cancel_reason, cancelled_by")


def _appointment(row):
    return Appointment(**dict(row))


def count(conn):
    return conn.execute("SELECT COUNT(*) AS n FROM appointments").fetchone()["n"]


def insert(conn, appt):
    conn.execute(f"INSERT INTO appointments ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                 (appt.id, appt.reference, appt.patient_id, appt.practitioner_id, appt.clinic_id, appt.type_code,
                  appt.starts_at, appt.duration_minutes, appt.status, appt.created_at, appt.cancelled_at,
                  appt.cancel_reason, appt.cancelled_by))
    return appt


def get(conn, appointment_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE id = ?", (appointment_id,)).fetchone()
    if row is None:
        raise NotFound("appointment", appointment_id)
    return _appointment(row)


def by_reference(conn, reference):
    row = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE reference = ?", (reference,)).fetchone()
    if row is None:
        raise NotFound("appointment", reference)
    return _appointment(row)


def taken_at(conn, practitioner_id, starts_at):
    """The practitioner's booked appointment at exactly this start, if any."""
    row = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE practitioner_id = ? AND starts_at = ?"
                       " AND status = 'booked'", (practitioner_id, starts_at)).fetchone()
    return _appointment(row) if row else None


def booked_between(conn, practitioner_id, start, end):
    """Booked appointments of one practitioner starting in [start, end), stamps."""
    rows = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE practitioner_id = ? AND status = 'booked'"
                        " AND starts_at >= ? AND starts_at < ? ORDER BY starts_at", (practitioner_id, start, end))
    return [_appointment(r) for r in rows]


def for_clinic_between(conn, clinic_id, start, end):
    rows = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE clinic_id = ? AND starts_at >= ? AND starts_at < ?"
                        " ORDER BY starts_at, practitioner_id", (clinic_id, start, end))
    return [_appointment(r) for r in rows]


def starting_between(conn, start, end, status="booked"):
    rows = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE status = ? AND starts_at >= ? AND starts_at < ?"
                        " ORDER BY starts_at, id", (status, start, end))
    return [_appointment(r) for r in rows]


def for_patient(conn, patient_id):
    rows = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE patient_id = ? ORDER BY starts_at DESC",
                        (patient_id,))
    return [_appointment(r) for r in rows]


def set_status(conn, appointment_id, status):
    conn.execute("UPDATE appointments SET status = ? WHERE id = ?", (status, appointment_id))
    return get(conn, appointment_id)


def mark_cancelled(conn, appointment_id, cancelled_at, reason, cancelled_by):
    conn.execute("UPDATE appointments SET status = 'cancelled', cancelled_at = ?, cancel_reason = ?, cancelled_by = ?"
                 " WHERE id = ?", (cancelled_at, reason, cancelled_by, appointment_id))
    return get(conn, appointment_id)


def cancelled_since(conn, mark):
    """Cancellations recorded after `mark` (a stamp), oldest first."""
    rows = conn.execute(f"SELECT {COLUMNS} FROM appointments WHERE status = 'cancelled' AND cancelled_at > ?"
                        " ORDER BY cancelled_at, id", (mark,))
    return [_appointment(r) for r in rows]
EOF

cat > booking/repos/clinics.py <<'EOF'
"""Clinics table."""
from booking.errors import NotFound
from booking.models import Clinic

COLUMNS = "id, code, name, address, phone, utc_offset_minutes, tz_label"


def _clinic(row):
    return Clinic(**dict(row))


def insert(conn, clinic):
    conn.execute(f"INSERT INTO clinics ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?)",
                 (clinic.id, clinic.code, clinic.name, clinic.address, clinic.phone, clinic.utc_offset_minutes,
                  clinic.tz_label))
    return clinic


def get(conn, clinic_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM clinics WHERE id = ?", (clinic_id,)).fetchone()
    if row is None:
        raise NotFound("clinic", clinic_id)
    return _clinic(row)


def by_code(conn, code):
    row = conn.execute(f"SELECT {COLUMNS} FROM clinics WHERE code = ?", (code.upper(),)).fetchone()
    if row is None:
        raise NotFound("clinic", code)
    return _clinic(row)


def all_clinics(conn):
    return [_clinic(r) for r in conn.execute(f"SELECT {COLUMNS} FROM clinics ORDER BY id")]
EOF

cat > booking/repos/jobs.py <<'EOF'
"""High-water marks for scheduled jobs, so each run picks up where the last one stopped."""


def mark(conn, job, default):
    row = conn.execute("SELECT mark FROM job_marks WHERE job = ?", (job,)).fetchone()
    return row["mark"] if row else default


def set_mark(conn, job, value):
    conn.execute("INSERT INTO job_marks (job, mark) VALUES (?, ?) ON CONFLICT (job) DO UPDATE SET mark = excluded.mark",
                 (job, value))
EOF

cat > booking/repos/messages.py <<'EOF'
"""The outbox: every SMS and email we send. A sender process delivers them; the service only queues."""
from booking.models import Message

COLUMNS = "id, channel, recipient, kind, appointment_id, subject, body, created_at"


def insert(conn, message):
    conn.execute(f"INSERT INTO messages ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                 (message.id, message.channel, message.recipient, message.kind, message.appointment_id,
                  message.subject, message.body, message.created_at))
    return message


def for_appointment(conn, appointment_id, kind=None):
    sql = f"SELECT {COLUMNS} FROM messages WHERE appointment_id = ?"
    args = [appointment_id]
    if kind:
        sql += " AND kind = ?"
        args.append(kind)
    return [Message(**dict(r)) for r in conn.execute(sql + " ORDER BY id", args)]


def of_kind(conn, kind, channel=None):
    sql = f"SELECT {COLUMNS} FROM messages WHERE kind = ?"
    args = [kind]
    if channel:
        sql += " AND channel = ?"
        args.append(channel)
    return [Message(**dict(r)) for r in conn.execute(sql + " ORDER BY id", args)]


def all_messages(conn):
    return [Message(**dict(r)) for r in conn.execute(f"SELECT {COLUMNS} FROM messages ORDER BY id")]
EOF

cat > booking/repos/patients.py <<'EOF'
"""Patients table."""
from booking.errors import NotFound
from booking.models import Patient

COLUMNS = "id, name, phone, email, sms_opt_in, member_number, created_at"


def _patient(row):
    data = dict(row)
    data["sms_opt_in"] = bool(data["sms_opt_in"])
    return Patient(**data)


def insert(conn, patient):
    conn.execute(f"INSERT INTO patients ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?)",
                 (patient.id, patient.name, patient.phone, patient.email, int(patient.sms_opt_in),
                  patient.member_number, patient.created_at))
    return patient


def get(conn, patient_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM patients WHERE id = ?", (patient_id,)).fetchone()
    if row is None:
        raise NotFound("patient", patient_id)
    return _patient(row)


def by_phone(conn, phone):
    row = conn.execute(f"SELECT {COLUMNS} FROM patients WHERE phone = ? ORDER BY id LIMIT 1", (phone,)).fetchone()
    return _patient(row) if row else None


def search(conn, term):
    like = f"%{term.lower()}%"
    rows = conn.execute(f"SELECT {COLUMNS} FROM patients WHERE lower(name) LIKE ? OR phone LIKE ? ORDER BY name",
                        (like, like))
    return [_patient(r) for r in rows]
EOF

cat > booking/repos/practitioners.py <<'EOF'
"""Practitioners and their weekly working hours."""
from booking.errors import NotFound
from booking.models import Practitioner, WorkingHours

COLUMNS = "id, clinic_id, name, title, practice_number, active"


def _practitioner(row):
    data = dict(row)
    data["active"] = bool(data["active"])
    return Practitioner(**data)


def insert(conn, practitioner):
    conn.execute(f"INSERT INTO practitioners ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?)",
                 (practitioner.id, practitioner.clinic_id, practitioner.name, practitioner.title,
                  practitioner.practice_number, int(practitioner.active)))
    return practitioner


def get(conn, practitioner_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM practitioners WHERE id = ?", (practitioner_id,)).fetchone()
    if row is None:
        raise NotFound("practitioner", practitioner_id)
    return _practitioner(row)


def for_clinic(conn, clinic_id, active_only=True):
    sql = f"SELECT {COLUMNS} FROM practitioners WHERE clinic_id = ?"
    if active_only:
        sql += " AND active = 1"
    return [_practitioner(r) for r in conn.execute(sql + " ORDER BY id", (clinic_id,))]


def all_practitioners(conn):
    return [_practitioner(r) for r in conn.execute(f"SELECT {COLUMNS} FROM practitioners ORDER BY id")]


def set_hours(conn, practitioner_id, weekday, opens, closes):
    conn.execute("INSERT OR REPLACE INTO working_hours (practitioner_id, weekday, opens, closes) VALUES (?, ?, ?, ?)",
                 (practitioner_id, weekday, opens, closes))


def hours(conn, practitioner_id):
    rows = conn.execute("SELECT practitioner_id, weekday, opens, closes FROM working_hours WHERE practitioner_id = ?"
                        " ORDER BY weekday", (practitioner_id,))
    return [WorkingHours(**dict(r)) for r in rows]


def hours_on(conn, practitioner_id, weekday):
    row = conn.execute("SELECT practitioner_id, weekday, opens, closes FROM working_hours"
                       " WHERE practitioner_id = ? AND weekday = ?", (practitioner_id, weekday)).fetchone()
    return WorkingHours(**dict(row)) if row else None
EOF

cat > booking/repos/sms_inbound.py <<'EOF'
"""Inbound SMS we have processed, keyed by the provider's message id so a redelivery is not applied twice."""


def seen(conn, provider_id):
    row = conn.execute("SELECT outcome FROM sms_inbound WHERE provider_id = ?", (provider_id,)).fetchone()
    return row["outcome"] if row else None


def record(conn, provider_id, sender, text, received_at, outcome):
    conn.execute("INSERT INTO sms_inbound (provider_id, sender, text, received_at, outcome) VALUES (?, ?, ?, ?, ?)",
                 (provider_id, sender, text, received_at, outcome))
EOF

cat > booking/repos/waitlist.py <<'EOF'
"""Waitlist entries: a patient waiting for a free slot with one practitioner between two days."""
from booking.errors import NotFound
from booking.models import WaitlistEntry

COLUMNS = ("id, patient_id, practitioner_id, type_code, from_day, to_day, status, created_at, offered_appointment_id,"
           " offered_starts_at, offered_at")


def _entry(row):
    return WaitlistEntry(**dict(row))


def insert(conn, entry):
    conn.execute(f"INSERT INTO waitlist ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                 (entry.id, entry.patient_id, entry.practitioner_id, entry.type_code, entry.from_day, entry.to_day,
                  entry.status, entry.created_at, entry.offered_appointment_id, entry.offered_starts_at,
                  entry.offered_at))
    return entry


def get(conn, entry_id):
    row = conn.execute(f"SELECT {COLUMNS} FROM waitlist WHERE id = ?", (entry_id,)).fetchone()
    if row is None:
        raise NotFound("waitlist entry", entry_id)
    return _entry(row)


def waiting_for(conn, practitioner_id, day):
    """Entries still waiting for this practitioner whose window covers `day` (ISO date), first come first served."""
    rows = conn.execute(f"SELECT {COLUMNS} FROM waitlist WHERE practitioner_id = ? AND status = 'waiting'"
                        " AND from_day <= ? AND to_day >= ? ORDER BY created_at, id", (practitioner_id, day, day))
    return [_entry(r) for r in rows]


def offered_before(conn, cutoff):
    rows = conn.execute(f"SELECT {COLUMNS} FROM waitlist WHERE status = 'offered' AND offered_at < ? ORDER BY id",
                        (cutoff,))
    return [_entry(r) for r in rows]


def for_patient(conn, patient_id):
    rows = conn.execute(f"SELECT {COLUMNS} FROM waitlist WHERE patient_id = ? ORDER BY created_at", (patient_id,))
    return [_entry(r) for r in rows]


def update(conn, entry_id, **changes):
    allowed = {"status", "offered_appointment_id", "offered_starts_at", "offered_at"}
    unknown = set(changes) - allowed
    if unknown:
        raise ValueError(f"cannot update {sorted(unknown)}")
    assignments = ", ".join(f"{name} = ?" for name in changes)
    conn.execute(f"UPDATE waitlist SET {assignments} WHERE id = ?", (*changes.values(), entry_id))
    return get(conn, entry_id)
EOF

: > booking/scheduling/__init__.py

cat > booking/scheduling/hours.py <<'EOF'
"""Working hours. Hours are kept as the clinic's wall-clock times; these helpers turn them into UTC."""
import datetime

from booking import closures
from booking.repos import practitioners

SLOT_MINUTES = 15


def window(conn, practitioner, clinic, day):
    """(opens, closes) in UTC for the practitioner on the clinic's local `day`, or None on a day off."""
    if closures.is_closed(clinic, day):
        return None
    hours = practitioners.hours_on(conn, practitioner.id, day.weekday())
    if hours is None:
        return None
    opens = datetime.datetime.combine(day, datetime.time.fromisoformat(hours.opens))
    closes = datetime.datetime.combine(day, datetime.time.fromisoformat(hours.closes))
    return clinic.to_utc(opens), clinic.to_utc(closes)


def local_day(clinic, moment):
    return clinic.local(moment).date()


def fits(conn, practitioner, clinic, start, minutes):
    """True when [start, start + minutes) lies inside the practitioner's hours on that local day."""
    hours = window(conn, practitioner, clinic, local_day(clinic, start))
    if hours is None:
        return False
    opens, closes = hours
    return opens <= start and start + datetime.timedelta(minutes=minutes) <= closes


def on_grid(clinic, moment):
    local = clinic.local(moment)
    return local.second == 0 and local.minute % SLOT_MINUTES == 0
EOF

cat > booking/scheduling/slots.py <<'EOF'
"""Free slots for one practitioner on one of the clinic's local days."""
import datetime

from booking.repos import appointments
from booking.scheduling import hours
from booking.timefmt import stamp


def available(conn, practitioner, clinic, day, appointment_type, now):
    """Start times (UTC datetimes) at which `appointment_type` could be booked, in order."""
    opening = hours.window(conn, practitioner, clinic, day)
    if opening is None:
        return []
    opens, closes = opening
    taken = {a.starts_at for a in appointments.booked_between(conn, practitioner.id, stamp(opens), stamp(closes))}
    length = datetime.timedelta(minutes=appointment_type.minutes)
    step = datetime.timedelta(minutes=hours.SLOT_MINUTES)
    free = []
    start = opens
    while start + length <= closes:
        if start > now and stamp(start) not in taken:
            free.append(start)
        start += step
    return free


def first_free(conn, practitioner, clinic, days, appointment_type, now):
    """The first free start across `days`, or None."""
    for day in days:
        found = available(conn, practitioner, clinic, day, appointment_type, now)
        if found:
            return found[0]
    return None
EOF

cat > booking/seed.py <<'EOF'
"""Demo data: the four clinics, their practitioners and hours, and a few patients. Used by tests and `seed`."""
from booking.models import Clinic, Patient, Practitioner
from booking.repos import clinics, patients, practitioners
from booking.timefmt import stamp

CLINICS = (
    Clinic("cln_01", "ACC", "Accra, Osu", "12 Oxford Street, Osu, Accra", "+233302000111", 0, "GMT"),
    Clinic("cln_02", "CPT", "Cape Town, Gardens", "4 Kloof Street, Gardens, Cape Town", "+27214000222", 120, "SAST"),
    Clinic("cln_03", "NBO", "Nairobi, Westlands", "9 Woodvale Grove, Westlands, Nairobi", "+254204000333", 180, "EAT"),
    Clinic("cln_04", "MRU", "Port Louis", "21 Rue Bourbon, Port Louis", "+2302000444", 240, "MUT"),
)

PRACTITIONERS = (
    Practitioner("prc_01", "cln_01", "Kwame Mensah", "Dr", "GH-MDC-20311"),
    Practitioner("prc_02", "cln_01", "Ama Owusu", "Nurse", "GH-NMC-55102"),
    Practitioner("prc_03", "cln_02", "Pieter Botha", "Dr", "ZA-HPCSA-0412207"),
    Practitioner("prc_04", "cln_02", "Thandi Dlamini", "Nurse", "ZA-SANC-1180446"),
    Practitioner("prc_05", "cln_03", "Grace Achieng", "Dr", "KE-KMPDC-A9921"),
    Practitioner("prc_06", "cln_04", "Anil Ramgoolam", "Dr", "MU-MC-3310"),
)

WEEKDAYS = range(5)
HOURS = {
    "prc_01": ("08:00", "16:00"),
    "prc_02": ("08:00", "13:00"),
    "prc_03": ("08:00", "16:00"),
    "prc_04": ("09:00", "17:00"),
    "prc_05": ("08:00", "16:00"),
    "prc_06": ("08:30", "15:30"),
}
SATURDAY = {"prc_02": ("09:00", "12:00"), "prc_04": ("09:00", "12:00")}

PATIENTS = (
    ("Abena Osei", "+233244100201", "abena.osei@example.org", True, "GHI-883201"),
    ("Thabo Mokoena", "+27821000302", "thabo.m@example.org", True, "DIS-4471902"),
    ("Wanjiru Kamau", "+254711000403", "wanjiru.k@example.org", True, None),
    ("Priya Doorgakant", "+23057000504", "priya.d@example.org", True, "SWAN-22019"),
    ("Kofi Boateng", "+233200100605", "kofi.b@example.org", False, None),
    ("Lerato Nkosi", "+27831000706", "lerato.n@example.org", True, "DIS-5500213"),
    ("Brian Otieno", "+254722000807", "", True, "JUB-11873"),
    ("Sophie Laurent", "+23059000908", "sophie.l@example.org", True, None),
)


def seed(service):
    """Insert the demo data. Returns the patients."""
    conn = service.conn
    for clinic in CLINICS:
        clinics.insert(conn, clinic)
    for practitioner in PRACTITIONERS:
        practitioners.insert(conn, practitioner)
        opens, closes = HOURS[practitioner.id]
        for weekday in WEEKDAYS:
            practitioners.set_hours(conn, practitioner.id, weekday, opens, closes)
        if practitioner.id in SATURDAY:
            practitioners.set_hours(conn, practitioner.id, 5, *SATURDAY[practitioner.id])
    created = stamp(service.now())
    result = []
    for n, (name, phone, email, sms, member) in enumerate(PATIENTS, start=1):
        result.append(patients.insert(conn, Patient(f"pat_{n:04d}", name, phone, email, sms, member, created)))
    return result
EOF

cat > booking/service.py <<'EOF'
"""The facade the API, the CLI and the scheduled jobs share."""
import dataclasses

from booking.appointments import attendance, book, cancel, reschedule
from booking.clock import SystemClock
from booking.config import Settings
from booking.db import connect
from booking.migrations import migrate
from booking.notifications import inbound, reminders
from booking.waitlist import housekeeping, join, offers, sweep


@dataclasses.dataclass
class Service:
    conn: object
    clock: object
    settings: Settings

    def now(self):
        return self.clock.now()

    def close(self):
        self.conn.close()

    def __del__(self):
        self.conn.close()

    def book(self, **kwargs):
        return book.book(self, **kwargs)

    def cancel(self, appointment_id, *, reason=None, by="patient_app"):
        return cancel.cancel(self, appointment_id, reason=reason, by=by)

    def reschedule(self, appointment_id, starts_at, *, by="front_desk"):
        return reschedule.reschedule(self, appointment_id, starts_at, by=by)

    def complete(self, appointment_id):
        return attendance.record(self, appointment_id, "completed")

    def no_show(self, appointment_id):
        return attendance.record(self, appointment_id, "no_show")

    def join_waitlist(self, **kwargs):
        return join.join(self, **kwargs)

    def withdraw(self, entry_id):
        return join.withdraw(self, entry_id)

    def accept_offer(self, entry_id):
        return offers.accept(self, entry_id)

    def sweep_waitlist(self):
        housekeeping.expire_windows(self)
        offers.expire(self)
        return sweep.sweep(self)

    def send_reminders(self):
        return reminders.run(self)

    def receive_sms(self, message):
        return inbound.handle(self, message)


def open_service(path=":memory:", clock=None, settings=None):
    conn = connect(path)
    migrate(conn)
    return Service(conn=conn, clock=clock or SystemClock(), settings=settings or Settings.from_env())
EOF

cat > booking/timefmt.py <<'EOF'
"""The one place timestamps become text and text becomes timestamps.

Timestamps are naive UTC datetimes in Python and `2026-12-14T07:30:00Z` text everywhere else: in the database,
in the API and in the partner export. The text form has a fixed width, so stored timestamps sort and compare
correctly as strings.
"""
import datetime

STAMP = "%Y-%m-%dT%H:%M:%SZ"


def stamp(moment):
    return moment.strftime(STAMP)


def parse_stamp(text):
    return datetime.datetime.strptime(text, STAMP)


def is_stamp(text):
    try:
        parse_stamp(text)
    except (TypeError, ValueError):
        return False
    return True


def parse_day(text):
    return datetime.date.fromisoformat(text)


def day_start(day):
    return datetime.datetime.combine(day, datetime.time())


def spoken_day(moment):
    """Mon 14 Dec"""
    return moment.strftime("%a %d %b")


def clock(moment):
    """07:30"""
    return moment.strftime("%H:%M")


def minutes_between(earlier, later):
    return int((later - earlier).total_seconds() // 60)
EOF

cat > booking/views.py <<'EOF'
"""Display fields for an appointment: names, day and time, so it reads the same wherever it is shown."""
import datetime

from booking.repos import appointment_types, clinics, practitioners
from booking.timefmt import clock, parse_stamp, spoken_day, stamp


def appointment_view(conn, appt):
    clinic = clinics.get(conn, appt.clinic_id)
    practitioner = practitioners.get(conn, appt.practitioner_id)
    kind = appointment_types.get(conn, appt.type_code)
    start = parse_stamp(appt.starts_at)
    end = start + datetime.timedelta(minutes=appt.duration_minutes)
    return {
        "id": appt.id,
        "reference": appt.reference,
        "status": appt.status,
        "starts_at": stamp(start),
        "ends_at": stamp(end),
        "day": spoken_day(start),
        "time": clock(start),
        "until": clock(end),
        "type": kind.code,
        "type_name": kind.name,
        "practitioner": practitioner.display_name,
        "clinic": clinic.name,
        "clinic_code": clinic.code,
        "address": clinic.address,
        "clinic_phone": clinic.phone,
    }
EOF

: > booking/waitlist/__init__.py

cat > booking/waitlist/housekeeping.py <<'EOF'
"""Closing waitlist entries whose window is over, so the queue and the morning summary stay honest."""
from booking.logs import get_logger
from booking.repos import clinics, practitioners, waitlist
from booking.scheduling import hours

log = get_logger("waitlist")


def stale(conn, now):
    """Waiting entries whose last day is over in their clinic's own time."""
    rows = conn.execute("SELECT id, practitioner_id, to_day FROM waitlist WHERE status = 'waiting' ORDER BY id")
    found = []
    for row in rows:
        practitioner = practitioners.get(conn, row["practitioner_id"])
        clinic = clinics.get(conn, practitioner.clinic_id)
        if hours.local_day(clinic, now).isoformat() > row["to_day"]:
            found.append(row["id"])
    return found


def expire_windows(service):
    ended = stale(service.conn, service.now())
    for entry_id in ended:
        waitlist.update(service.conn, entry_id, status="expired")
    if ended:
        log.info("%d waitlist entries expired", len(ended))
    return ended
EOF

cat > booking/waitlist/join.py <<'EOF'
"""Joining and leaving the waitlist."""
import datetime

from booking import ids
from booking.errors import Conflict, ValidationError
from booking.logs import get_logger
from booking.models import WaitlistEntry
from booking.repos import appointment_types, patients, practitioners, waitlist
from booking.timefmt import stamp

log = get_logger("waitlist")

MAX_WINDOW_DAYS = 60


def join(service, *, patient_id, practitioner_id, type_code, from_day, to_day):
    """Wait for a slot with a practitioner on any day from `from_day` to `to_day` (dates, the clinic's days)."""
    conn = service.conn
    patient = patients.get(conn, patient_id)
    practitioner = practitioners.get(conn, practitioner_id)
    kind = appointment_types.get(conn, type_code)
    if to_day < from_day:
        raise ValidationError("invalid_window", "to must not be before from")
    if (to_day - from_day).days > MAX_WINDOW_DAYS:
        raise ValidationError("invalid_window", f"a waitlist window is at most {MAX_WINDOW_DAYS} days")
    if to_day < service.now().date():
        raise ValidationError("invalid_window", "the window is already over")
    for entry in waitlist.for_patient(conn, patient.id):
        if entry.practitioner_id == practitioner.id and entry.status in ("waiting", "offered"):
            raise Conflict("already_waiting", f"{patient.id} is already waiting for {practitioner.display_name}")
    entry = waitlist.insert(conn, WaitlistEntry(
        id=ids.next_id(conn, "wl", "waitlist"),
        patient_id=patient.id,
        practitioner_id=practitioner.id,
        type_code=kind.code,
        from_day=from_day.isoformat(),
        to_day=to_day.isoformat(),
        status="waiting",
        created_at=stamp(service.now()),
    ))
    log.info("%s joined the waitlist for %s (%s, %s..%s)", patient.id, practitioner.id, kind.code, entry.from_day,
             entry.to_day)
    return entry


def withdraw(service, entry_id):
    entry = waitlist.get(service.conn, entry_id)
    if entry.status not in ("waiting", "offered"):
        raise Conflict("not_waiting", f"waitlist entry {entry.id} is {entry.status}")
    return waitlist.update(service.conn, entry.id, status="withdrawn")


def days_of(entry):
    first = datetime.date.fromisoformat(entry.from_day)
    last = datetime.date.fromisoformat(entry.to_day)
    return [first + datetime.timedelta(days=n) for n in range((last - first).days + 1)]
EOF

cat > booking/waitlist/offers.py <<'EOF'
"""Offers of freed slots to waiting patients: making, accepting and expiring them."""
import datetime

from booking.appointments.book import book
from booking.db import transaction
from booking.errors import Conflict
from booking.logs import get_logger
from booking.notifications import patient_messages
from booking.repos import waitlist
from booking.timefmt import parse_stamp, stamp

log = get_logger("waitlist")


def offer(service, entry, freed):
    entry = waitlist.update(service.conn, entry.id, status="offered", offered_appointment_id=freed.id,
                            offered_starts_at=freed.starts_at, offered_at=stamp(service.now()))
    patient_messages.waitlist_offer(service, entry, freed)
    log.info("offered %s's slot at %s to %s (%s)", freed.id, freed.starts_at, entry.patient_id, entry.id)
    return entry


def _expired(service, entry):
    hold = datetime.timedelta(minutes=service.settings.offer_hold_minutes)
    return parse_stamp(entry.offered_at) + hold <= service.now()


def accept(service, entry_id):
    """Book the offered slot for the waiting patient. Returns (entry, appointment)."""
    conn = service.conn
    entry = waitlist.get(conn, entry_id)
    if entry.status != "offered":
        raise Conflict("no_offer", f"waitlist entry {entry.id} has no open offer")
    if _expired(service, entry):
        waitlist.update(conn, entry.id, status="waiting", offered_appointment_id=None, offered_starts_at=None,
                        offered_at=None)
        raise Conflict("offer_expired", "the offer has expired")
    with transaction(conn):
        appt = book(service, patient_id=entry.patient_id, practitioner_id=entry.practitioner_id,
                    type_code=entry.type_code, starts_at=entry.offered_starts_at, channel="waitlist")
        entry = waitlist.update(conn, entry.id, status="booked")
    log.info("%s accepted the offer on %s: %s", entry.patient_id, entry.id, appt.reference)
    return entry, appt


def expire(service):
    """Put patients whose offer lapsed back in the queue."""
    hold = datetime.timedelta(minutes=service.settings.offer_hold_minutes)
    lapsed = waitlist.offered_before(service.conn, stamp(service.now() - hold))
    for entry in lapsed:
        waitlist.update(service.conn, entry.id, status="waiting", offered_appointment_id=None,
                        offered_starts_at=None, offered_at=None)
    if lapsed:
        log.info("%d waitlist offers lapsed", len(lapsed))
    return lapsed
EOF

cat > booking/waitlist/sweep.py <<'EOF'
"""The waitlist sweep. Cron runs it every five minutes: each slot freed by a cancellation since the last sweep is
offered to the first patient waiting for that practitioner on that day."""
import datetime

from booking.logs import get_logger
from booking.repos import appointment_types, appointments, clinics, jobs, waitlist
from booking.scheduling import hours
from booking.timefmt import parse_stamp, stamp
from booking.waitlist import offers

log = get_logger("waitlist")

JOB = "waitlist_sweep"
FIRST_RUN_LOOKBACK = datetime.timedelta(hours=1)


def sweep(service):
    conn = service.conn
    now = service.now()
    since = jobs.mark(conn, JOB, stamp(now - FIRST_RUN_LOOKBACK))
    freed = appointments.cancelled_since(conn, since)
    made = []
    for appt in freed:
        start = parse_stamp(appt.starts_at)
        if start <= now:
            continue
        if appointments.taken_at(conn, appt.practitioner_id, appt.starts_at):
            continue
        clinic = clinics.get(conn, appt.clinic_id)
        day = hours.local_day(clinic, start).isoformat()
        for entry in waitlist.waiting_for(conn, appt.practitioner_id, day):
            if appointment_types.get(conn, entry.type_code).minutes <= appt.duration_minutes:
                made.append(offers.offer(service, entry, appt))
                break
    jobs.set_mark(conn, JOB, stamp(now))
    log.info("waitlist sweep: %d new cancellations since %s, %d offers", len(freed), since, len(made))
    return made
EOF

cat > docs/api.md <<'EOF'
# Booking API

Used by the Baobab patient app (iOS and Android). Requests and responses are JSON. Errors are
`{"error": {"code": ..., "message": ...}}` with HTTP 400 (invalid request), 404 (no such thing) or 409 (conflict).

## Conventions

- **Timestamps** are UTC, always in the form `2026-12-14T07:30:00Z`: seconds, no fractions, a literal `Z`. The
  app parses them with that fixed pattern and converts them to the clinic's time on the phone. Requests that
  carry a timestamp must use the same form.
- **Dates** are `2026-12-14`. A `date` for slots is the clinic's own calendar day.
- **Ids** are prefixed: `cln_`, `prc_`, `pat_`, `apt_`, `wl_`. Appointments can also be looked up by booking
  reference (`BK-7Q4K2M`).

## Clinics and practitioners

- `GET /clinics`, `GET /clinics/{id}`: `id`, `code`, `name`, `address`, `phone`.
- `GET /clinics/{id}/practitioners`, `GET /practitioners/{id}`: `id`, `clinic_id`, `name`, `active`.
- `GET /appointment-types`: `code`, `name`, `minutes`.
- `GET /practitioners/{id}/slots?date=2026-12-14&type=INITIAL`: the free start times for that type on the
  clinic's day, each `{"starts_at", "ends_at"}`.

## Patients

- `POST /patients` with `name`, `phone` (international format), optional `email`, `sms_opt_in` (boolean, default
  true) and `member_number` (medical aid or travel insurer). 201 with the patient.
- `GET /patients/{id}`: `id`, `name`, `phone`, `email`, `sms_opt_in`, `member_number`, `created_at`.
- `GET /patients/{id}/appointments[?status=booked]`: newest first.

## Appointments

`POST /appointments` with `patient_id`, `practitioner_id`, `starts_at` and optional `type` (default `CONSULT`).
201 with the appointment, or 400 (`in_the_past`, `off_grid`, `outside_hours`, `invalid_timestamp`), or 409
`slot_taken` when the practitioner already has an appointment at that time.

An appointment:

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | `apt_0001` |
| `reference` | string | `BK-7Q4K2M`, what the patient quotes and replies with |
| `patient_id`, `practitioner_id`, `clinic_id` | string | |
| `practitioner_name`, `clinic_name` | string | for display |
| `type` | string | appointment type code |
| `starts_at`, `ends_at` | timestamp | |
| `duration_minutes` | integer | |
| `status` | string | `booked`, `completed`, `no_show` or `cancelled` |
| `created_at` | timestamp | when it was booked |
| `cancelled_at` | timestamp or null | when it was cancelled; for an SMS reply, when the patient sent it |
| `cancel_reason` | string or null | |
| `cancelled_by` | string or null | `patient_app`, `front_desk` or `sms` |

- `GET /appointments/{id or reference}`
- `POST /appointments/{id}/cancel` with optional `reason`. 409 `not_cancellable` unless booked.
- `POST /appointments/{id}/reschedule` with `starts_at`: cancels it and books the new time; 201 with the new one.
- `POST /appointments/{id}/complete`, `POST /appointments/{id}/no-show`: front desk only.

## Waitlist

- `POST /waitlist` with `patient_id`, `practitioner_id`, `from`, `to` (dates) and optional `type`.
- `GET /waitlist/{id}`: `id`, `patient_id`, `practitioner_id`, `type`, `from`, `to`, `status`, `created_at` and
  `offer` (`{"starts_at", "offered_at"}` while an offer is open, otherwise null).
- `POST /waitlist/{id}/accept`: books the offered slot. 409 `no_offer` or `offer_expired`.
- `POST /waitlist/{id}/withdraw`

## Reports

- `GET /reports/utilisation?clinic=CPT&date=2026-12-14`
- `GET /reports/attendance?from=2026-11-01&to=2026-11-30`

## SMS provider

`POST /sms/inbound` is for the SMS provider, not the app. See `docs/sms.md`.
EOF

cat > docs/operations.md <<'EOF'
# Operations

Production runs on one host with four API workers behind the load balancer, sharing `/srv/booking/booking.db`.
Logs go to `/var/log/booking/` and are rotated monthly; a copy of a month's log is what support attaches to
tickets. Times in the logs are UTC. `req=` ties the lines of one API request together.

## Scheduled jobs (cron, UTC)

| When | Command |
| --- | --- |
| minute 0 of every hour | `python3 -m booking --db /srv/booking/booking.db reminders` |
| every 5 minutes | `python3 -m booking --db /srv/booking/booking.db waitlist-sweep` |
| 01:30 every night | `python3 scripts/nightly_export.py --db /srv/booking/booking.db --drop /srv/practica-drop` |

## Settings

| Variable | Default | |
| --- | --- | --- |
| `BOOKING_SMS_SENDER` | `BAOBAB` | sender id on outbound SMS |
| `BOOKING_EMAIL_SENDER` | `appointments@baobab-clinics.example` | |
| `BOOKING_REMINDER_HOURS` | `24` | how long before an appointment its reminder goes out |
| `BOOKING_OFFER_HOLD_MINUTES` | `120` | how long a waitlist offer holds |
| `BOOKING_LATE_CANCEL_HOURS` | `12` | cancellations closer to the start than this count as late |
| `BOOKING_EXPORT_DIR` | `exports` | where visits files are written |

## Releases

Releases go out at about 07:30 UTC on the date in `CHANGELOG.md`. Migrations run when the first worker starts.
EOF

cat > docs/partner-export.md <<'EOF'
# The visits file for Practica

Practica, the practice-management system our clinicians keep their notes in, imports one file from us every
night. `scripts/nightly_export.py` writes it at 01:30 UTC and copies it to the drop folder Practica collects from.

- Name: `baobab-visits-YYYYMMDD.csv`, for one UTC day.
- Contents: every appointment that starts that UTC day, whatever its status, ordered by start then id.
- CSV, UTF-8, comma-separated, CRLF line endings, one header row. Empty cells for missing values.
- Timestamps in the same form as the API: UTC, `2026-12-14T07:30:00Z`.

## Columns

Practica's importer reads the columns by position and rejects a file whose header row is not exactly this one.

| # | Column | Notes |
| --- | --- | --- |
| 1 | `id` | |
| 2 | `reference` | |
| 3 | `patient_id` | |
| 4 | `practitioner_id` | |
| 5 | `clinic_id` | |
| 6 | `starts_at` | |
| 7 | `status` | `booked`, `completed`, `no_show`, `cancelled` |
| 8 | `created_at` | |
| 9 | `cancelled_at` | empty unless cancelled |
| 10 | `cancel_reason` | |
| 11 | `type_code` | added in file version 2 (October 2026) |
| 12 | `duration_minutes` | added in file version 2 |
| 13 | `cancelled_by` | added in file version 3 (November 2026) |
| 14 | `clinic_code` | |
| 15 | `practice_number` | the practitioner's registration number |
| 16 | `member_number` | the patient's medical aid or insurer number, if any |

Practica plans each new file version with us months ahead and switches their importer on an agreed date.
EOF

cat > docs/sms.md <<'EOF'
# SMS

We send and receive SMS through Kisima SMS. Outbound messages go through the outbox (`messages` table); the
sender process hands them to Kisima. Every outbound SMS must fit one segment of 160 characters, because Kisima
bills per segment and patients' phones split longer ones unpredictably.

## Replies

Kisima posts each reply a patient sends to our sender id to `POST /sms/inbound`:

```json
{"id": "ksm_7f3a90c2e1", "from": "+254711000403", "to": "BAOBAB", "text": "CANCEL BK-7Q4K2M",
 "received_at": "2026-11-23 16:02:11"}
```

- `id` is Kisima's message id. Kisima posts a message again if we do not answer 200 within 15 seconds, so the
  same id can arrive more than once.
- `received_at` is when the reply reached Kisima, in UTC, in Kisima's own format `YYYY-MM-DD HH:MM:SS`.
- `to` is always our sender id and is ignored.

The only command is `CANCEL <reference>`, in any letter case. A reply from a number other than the patient's is
ignored. Anything we cannot read gets a help message back.
EOF

cat > scripts/nightly_export.py <<'EOF'
"""Nightly job: write yesterday's visits file and copy it to the partner's drop folder.

    python3 scripts/nightly_export.py --db /srv/booking/booking.db --drop /srv/partner-drop
"""
import argparse
import datetime
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from booking.export import partner  # noqa: E402
from booking.logs import configure, get_logger  # noqa: E402
from booking.service import open_service  # noqa: E402

log = get_logger("export")


def main(argv=None):
    configure()
    p = argparse.ArgumentParser()
    p.add_argument("--db", required=True)
    p.add_argument("--drop", required=True)
    p.add_argument("--date", default=None, help="UTC day to export (default: yesterday)")
    args = p.parse_args(argv)
    service = open_service(args.db)
    day = datetime.date.fromisoformat(args.date) if args.date else service.now().date() - datetime.timedelta(days=1)
    path = partner.write(service.conn, day, service.settings.export_dir)
    os.makedirs(args.drop, exist_ok=True)
    shutil.copy(path, os.path.join(args.drop, os.path.basename(path)))
    log.info("delivered %s to %s", os.path.basename(path), args.drop)
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF

: > tests/__init__.py

cat > tests/helpers.py <<'EOF'
"""Shared fixtures: a seeded in-memory service with a pinned clock."""
import datetime
import logging
import os

from booking.api.app import handle
from booking.clock import FixedClock
from booking.config import Settings
from booking.repos import messages
from booking.seed import seed
from booking.service import open_service

logging.getLogger("booking").setLevel(os.environ.get("BOOKING_LOG_LEVEL", "WARNING"))

NOW = datetime.datetime(2026, 12, 10, 9, 0)  # Thursday
MONDAY = datetime.date(2026, 12, 14)


def make_service(now=NOW, **settings):
    return open_service(":memory:", clock=FixedClock(now), settings=Settings(**settings))


def seeded(now=NOW, **settings):
    """A service with the demo clinics, practitioners and patients."""
    service = make_service(now, **settings)
    seed(service)
    return service


def at(text):
    """'2026-12-14 07:30' -> datetime"""
    return datetime.datetime.fromisoformat(text)


def book(service, patient="pat_0001", practitioner="prc_01", starts_at="2026-12-14T09:00:00Z", type_code="CONSULT",
         channel="patient_app"):
    return service.book(patient_id=patient, practitioner_id=practitioner, type_code=type_code, starts_at=starts_at,
                        channel=channel)


def api(service, method, path, body=None, query=None):
    return handle(service, method, path, body, query)


def sent(service, kind=None, channel=None):
    found = messages.all_messages(service.conn)
    return [m for m in found if kind in (None, m.kind) and channel in (None, m.channel)]
EOF

cat > tests/test_agenda.py <<'EOF'
import unittest

from booking import agenda
from booking.repos import clinics
from tests.helpers import MONDAY, at, book, seeded


class AgendaTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.first = book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")
        self.second = book(self.service, patient="pat_0006", practitioner="prc_04", type_code="VACCINE",
                           starts_at="2026-12-14T07:00:00Z")

    def test_heading(self):
        self.assertEqual(agenda.render(self.service.conn, "CPT", MONDAY).splitlines()[0],
                         "Cape Town, Gardens: Mon 14 Dec 2026 (times UTC)")

    def test_rows_in_start_order(self):
        rows = agenda.entries(self.service.conn, clinics.by_code(self.service.conn, "CPT"), MONDAY)
        self.assertEqual([r["reference"] for r in rows], [self.second.reference, self.first.reference])

    def test_row_shows_times_people_and_reference(self):
        text = agenda.render(self.service.conn, "CPT", MONDAY)
        line = next(l for l in text.splitlines() if self.first.reference in l)
        self.assertTrue(line.strip().startswith("07:30-08:00"))
        self.assertIn("Dr Pieter Botha", line)
        self.assertIn("Thabo Mokoena", line)

    def test_other_clinics_are_left_out(self):
        book(self.service, starts_at="2026-12-14T09:00:00Z")
        self.assertEqual(len(agenda.render(self.service.conn, "CPT", MONDAY).splitlines()), 3)

    def test_status_marks(self):
        self.service.cancel(self.first.id)
        self.service.clock.set(at("2026-12-14 07:20"))
        self.service.no_show(self.second.id)
        lines = agenda.render(self.service.conn, "CPT", MONDAY).splitlines()
        self.assertTrue(lines[1].endswith("NO SHOW"))
        self.assertTrue(lines[2].endswith("cancelled"))

    def test_empty_day(self):
        self.assertIn("no appointments", agenda.render(self.service.conn, "NBO", MONDAY))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_appointments.py <<'EOF'
import unittest

from tests.helpers import api, at, seeded


class AppointmentApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def create(self, **overrides):
        body = {"patient_id": "pat_0001", "practitioner_id": "prc_01", "starts_at": "2026-12-14T09:00:00Z"}
        body.update(overrides)
        return api(self.service, "POST", "/appointments", body)

    def test_create(self):
        status, body = self.create(type="INITIAL")
        self.assertEqual(status, 201)
        self.assertEqual(body, {
            "id": "apt_0001",
            "reference": body["reference"],
            "patient_id": "pat_0001",
            "practitioner_id": "prc_01",
            "practitioner_name": "Dr Kwame Mensah",
            "clinic_id": "cln_01",
            "clinic_name": "Accra, Osu",
            "type": "INITIAL",
            "starts_at": "2026-12-14T09:00:00Z",
            "ends_at": "2026-12-14T09:45:00Z",
            "duration_minutes": 45,
            "status": "booked",
            "created_at": "2026-12-10T09:00:00Z",
            "cancelled_at": None,
            "cancel_reason": None,
            "cancelled_by": None,
        })

    def test_show_by_id_and_by_reference(self):
        created = self.create()[1]
        self.assertEqual(api(self.service, "GET", f"/appointments/{created['id']}")[1], created)
        self.assertEqual(api(self.service, "GET", f"/appointments/{created['reference']}")[1], created)

    def test_unknown(self):
        self.assertEqual(api(self.service, "GET", "/appointments/apt_0999")[0], 404)

    def test_timestamp_must_be_utc_with_z(self):
        for value in ("2026-12-14 09:00:00", "2026-12-14T09:00:00+00:00", "2026-12-14T09:00", 1765702800):
            with self.subTest(value=value):
                status, body = self.create(starts_at=value)
                self.assertEqual(status, 400)
                self.assertIn(body["error"]["code"], ("invalid_timestamp", "invalid_field"))

    def test_missing_field(self):
        status, body = api(self.service, "POST", "/appointments", {"patient_id": "pat_0001", "starts_at": "2026-12-14T09:00:00Z"})
        self.assertEqual((status, body["error"]["code"], body["error"]["details"]), (400, "missing_field", {"field": "practitioner_id"}))

    def test_taken_slot(self):
        self.create()
        status, body = self.create(patient_id="pat_0005")
        self.assertEqual((status, body["error"]["code"]), (409, "slot_taken"))

    def test_outside_hours(self):
        status, body = self.create(starts_at="2026-12-14T17:00:00Z")
        self.assertEqual((status, body["error"]["code"]), (400, "outside_hours"))

    def test_cancel(self):
        created = self.create()[1]
        self.service.clock.advance(minutes=30)
        status, body = api(self.service, "POST", f"/appointments/{created['id']}/cancel", {"reason": "flight moved"})
        self.assertEqual(status, 200)
        self.assertEqual((body["status"], body["cancelled_at"], body["cancel_reason"], body["cancelled_by"]),
                         ("cancelled", "2026-12-10T09:30:00Z", "flight moved", "patient_app"))

    def test_cancel_by_reference(self):
        created = self.create()[1]
        self.assertEqual(api(self.service, "POST", f"/appointments/{created['reference']}/cancel")[1]["status"], "cancelled")

    def test_cancel_twice(self):
        created = self.create()[1]
        api(self.service, "POST", f"/appointments/{created['id']}/cancel")
        self.assertEqual(api(self.service, "POST", f"/appointments/{created['id']}/cancel")[0], 409)

    def test_reschedule(self):
        created = self.create()[1]
        status, body = api(self.service, "POST", f"/appointments/{created['id']}/reschedule", {"starts_at": "2026-12-15T11:00:00Z"})
        self.assertEqual((status, body["starts_at"], body["ends_at"]), (201, "2026-12-15T11:00:00Z", "2026-12-15T11:30:00Z"))
        self.assertEqual(api(self.service, "GET", f"/appointments/{created['id']}")[1]["status"], "cancelled")

    def test_complete_and_no_show(self):
        first = self.create()[1]
        second = self.create(starts_at="2026-12-14T10:00:00Z")[1]
        self.service.clock.set(at("2026-12-14 11:00"))
        self.assertEqual(api(self.service, "POST", f"/appointments/{first['id']}/complete")[1]["status"], "completed")
        self.assertEqual(api(self.service, "POST", f"/appointments/{second['id']}/no-show")[1]["status"], "no_show")

    def test_complete_too_early(self):
        created = self.create()[1]
        self.assertEqual(api(self.service, "POST", f"/appointments/{created['id']}/complete")[0], 409)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_clinics.py <<'EOF'
import unittest

from tests.helpers import api, book, seeded


class ClinicApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_list_clinics(self):
        status, body = api(self.service, "GET", "/clinics")
        self.assertEqual(status, 200)
        self.assertEqual(body["clinics"][1], {"id": "cln_02", "code": "CPT", "name": "Cape Town, Gardens",
                                              "address": "4 Kloof Street, Gardens, Cape Town", "phone": "+27214000222"})

    def test_unknown_clinic(self):
        status, body = api(self.service, "GET", "/clinics/cln_99")
        self.assertEqual((status, body["error"]["code"]), (404, "not_found"))

    def test_practitioners_of_a_clinic(self):
        status, body = api(self.service, "GET", "/clinics/cln_01/practitioners")
        self.assertEqual([p["name"] for p in body["practitioners"]], ["Dr Kwame Mensah", "Nurse Ama Owusu"])

    def test_practitioner(self):
        self.assertEqual(api(self.service, "GET", "/practitioners/prc_05")[1],
                         {"id": "prc_05", "clinic_id": "cln_03", "name": "Dr Grace Achieng", "active": True})

    def test_appointment_types(self):
        body = api(self.service, "GET", "/appointment-types")[1]
        self.assertIn({"code": "INITIAL", "name": "Initial travel-health assessment", "minutes": 45}, body["types"])

    def test_slots(self):
        status, body = api(self.service, "GET", "/practitioners/prc_03/slots", query={"date": "2026-12-14", "type": "INITIAL"})
        self.assertEqual(status, 200)
        self.assertEqual((body["date"], body["type"]), ("2026-12-14", "INITIAL"))
        self.assertEqual(body["slots"][0], {"starts_at": "2026-12-14T06:00:00Z", "ends_at": "2026-12-14T06:45:00Z"})

    def test_slots_default_to_consultations(self):
        body = api(self.service, "GET", "/practitioners/prc_01/slots", query={"date": "2026-12-14"})[1]
        self.assertEqual((body["type"], len(body["slots"])), ("CONSULT", 31))

    def test_slots_leave_out_booked_starts(self):
        book(self.service, type_code="VACCINE", starts_at="2026-12-14T08:00:00Z")
        body = api(self.service, "GET", "/practitioners/prc_01/slots", query={"date": "2026-12-14"})[1]
        self.assertEqual(body["slots"][0]["starts_at"], "2026-12-14T08:15:00Z")

    def test_slots_need_a_date(self):
        status, body = api(self.service, "GET", "/practitioners/prc_01/slots", query={"date": "14/12/2026"})
        self.assertEqual((status, body["error"]["code"]), (400, "invalid_date"))

    def test_no_route(self):
        self.assertEqual(api(self.service, "GET", "/nothing")[0], 404)
        self.assertEqual(api(self.service, "DELETE", "/clinics")[0], 405)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_patients.py <<'EOF'
import unittest

from tests.helpers import api, book, seeded


class PatientApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_register(self):
        status, body = api(self.service, "POST", "/patients", {"name": "Naledi Khumalo", "phone": "+27829990001",
                                                               "email": "naledi@example.org", "member_number": "DIS-1"})
        self.assertEqual(status, 201)
        self.assertEqual(body, {"id": "pat_0009", "name": "Naledi Khumalo", "phone": "+27829990001",
                                "email": "naledi@example.org", "sms_opt_in": True, "member_number": "DIS-1",
                                "created_at": "2026-12-10T09:00:00Z"})

    def test_sms_opt_in_must_be_a_boolean(self):
        status, body = api(self.service, "POST", "/patients", {"name": "N", "phone": "+27829990001", "sms_opt_in": "no"})
        self.assertEqual((status, body["error"]["code"]), (400, "invalid_field"))

    def test_show(self):
        body = api(self.service, "GET", "/patients/pat_0005")[1]
        self.assertEqual((body["name"], body["sms_opt_in"], body["member_number"]), ("Kofi Boateng", False, None))

    def test_appointments_newest_first(self):
        first = book(self.service, starts_at="2026-12-14T09:00:00Z")
        second = book(self.service, starts_at="2026-12-16T09:00:00Z")
        body = api(self.service, "GET", "/patients/pat_0001/appointments")[1]
        self.assertEqual([a["id"] for a in body["appointments"]], [second.id, first.id])
        self.assertEqual(body["appointments"][0]["starts_at"], "2026-12-16T09:00:00Z")

    def test_appointments_by_status(self):
        first = book(self.service, starts_at="2026-12-14T09:00:00Z")
        book(self.service, starts_at="2026-12-16T09:00:00Z")
        self.service.cancel(first.id)
        body = api(self.service, "GET", "/patients/pat_0001/appointments", query={"status": "cancelled"})[1]
        self.assertEqual([a["id"] for a in body["appointments"]], [first.id])

    def test_unknown_patient(self):
        self.assertEqual(api(self.service, "GET", "/patients/pat_0999/appointments")[0], 404)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_waitlist.py <<'EOF'
import unittest

from tests.helpers import api, book, seeded


class WaitlistApiTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.service.sweep_waitlist()

    def join(self, **overrides):
        body = {"patient_id": "pat_0003", "practitioner_id": "prc_05", "from": "2026-12-14", "to": "2026-12-18"}
        body.update(overrides)
        return api(self.service, "POST", "/waitlist", body)

    def test_join(self):
        status, body = self.join(type="FOLLOWUP")
        self.assertEqual(status, 201)
        self.assertEqual(body, {"id": "wl_0001", "patient_id": "pat_0003", "practitioner_id": "prc_05", "type": "FOLLOWUP",
                                "from": "2026-12-14", "to": "2026-12-18", "status": "waiting",
                                "created_at": "2026-12-10T09:00:00Z", "offer": None})

    def test_bad_dates(self):
        status, body = self.join(to="next week")
        self.assertEqual((status, body["error"]["code"]), (400, "invalid_date"))

    def test_offer_and_accept(self):
        appt = book(self.service, patient="pat_0007", practitioner="prc_05", starts_at="2026-12-15T07:00:00Z")
        entry = self.join()[1]
        self.service.clock.advance(minutes=1)
        self.service.cancel(appt.id, by="front_desk")
        self.service.clock.advance(minutes=4)
        self.service.sweep_waitlist()
        shown = api(self.service, "GET", f"/waitlist/{entry['id']}")[1]
        self.assertEqual(shown["offer"], {"starts_at": "2026-12-15T07:00:00Z", "offered_at": "2026-12-10T09:05:00Z"})
        status, body = api(self.service, "POST", f"/waitlist/{entry['id']}/accept")
        self.assertEqual((status, body["waitlist"]["status"], body["appointment"]["patient_id"]),
                         (201, "booked", "pat_0003"))

    def test_accept_without_offer(self):
        entry = self.join()[1]
        status, body = api(self.service, "POST", f"/waitlist/{entry['id']}/accept")
        self.assertEqual((status, body["error"]["code"]), (409, "no_offer"))

    def test_withdraw(self):
        entry = self.join()[1]
        self.assertEqual(api(self.service, "POST", f"/waitlist/{entry['id']}/withdraw")[1]["status"], "withdrawn")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_attendance.py <<'EOF'
import unittest

from booking.errors import Conflict
from tests.helpers import at, book, seeded


class AttendanceTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service)

    def test_complete_after_the_start(self):
        self.service.clock.set(at("2026-12-14 09:10"))
        self.assertEqual(self.service.complete(self.appt.id).status, "completed")

    def test_no_show(self):
        self.service.clock.set(at("2026-12-14 09:40"))
        self.assertEqual(self.service.no_show(self.appt.id).status, "no_show")

    def test_not_before_the_start(self):
        with self.assertRaises(Conflict) as caught:
            self.service.complete(self.appt.id)
        self.assertEqual(caught.exception.code, "not_started")

    def test_only_booked_appointments(self):
        self.service.cancel(self.appt.id)
        self.service.clock.set(at("2026-12-14 09:40"))
        with self.assertRaises(Conflict):
            self.service.no_show(self.appt.id)

    def test_only_once(self):
        self.service.clock.set(at("2026-12-14 09:40"))
        self.service.complete(self.appt.id)
        with self.assertRaises(Conflict):
            self.service.no_show(self.appt.id)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_booking.py <<'EOF'
import unittest

from booking.errors import Conflict, NotFound, ValidationError
from tests.helpers import book, seeded, sent


class BookingTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_books_a_consultation(self):
        appt = book(self.service)
        self.assertEqual((appt.id, appt.status, appt.type_code, appt.duration_minutes), ("apt_0001", "booked", "CONSULT", 30))
        self.assertEqual(appt.clinic_id, "cln_01")
        self.assertEqual(appt.created_at, "2026-12-10T09:00:00Z")

    def test_duration_comes_from_the_type(self):
        self.assertEqual(book(self.service, type_code="INITIAL").duration_minutes, 45)
        self.assertEqual(book(self.service, type_code="VACCINE", starts_at="2026-12-14T11:00:00Z").duration_minutes, 15)

    def test_each_booking_gets_its_own_reference(self):
        first = book(self.service)
        second = book(self.service, starts_at="2026-12-14T10:00:00Z")
        self.assertNotEqual(first.reference, second.reference)

    def test_same_start_is_refused(self):
        book(self.service)
        with self.assertRaises(Conflict) as caught:
            book(self.service, patient="pat_0005")
        self.assertEqual(caught.exception.code, "slot_taken")

    def test_same_start_with_another_practitioner_is_fine(self):
        book(self.service)
        self.assertEqual(book(self.service, practitioner="prc_02").practitioner_id, "prc_02")

    def test_start_freed_by_a_cancellation_can_be_booked(self):
        self.service.cancel(book(self.service).id)
        self.assertEqual(book(self.service, patient="pat_0005").status, "booked")

    def test_past_is_refused(self):
        with self.assertRaises(ValidationError) as caught:
            book(self.service, starts_at="2026-12-09T09:00:00Z")
        self.assertEqual(caught.exception.code, "in_the_past")

    def test_off_grid_is_refused(self):
        with self.assertRaises(ValidationError) as caught:
            book(self.service, starts_at="2026-12-14T09:10:00Z")
        self.assertEqual(caught.exception.code, "off_grid")

    def test_outside_hours_is_refused(self):
        for starts_at in ("2026-12-14T07:45:00Z", "2026-12-14T15:45:00Z", "2026-12-13T09:00:00Z"):
            with self.subTest(starts_at=starts_at), self.assertRaises(ValidationError) as caught:
                book(self.service, starts_at=starts_at)
            self.assertEqual(caught.exception.code, "outside_hours")

    def test_cape_town_hours_are_local(self):
        self.assertEqual(book(self.service, practitioner="prc_03", starts_at="2026-12-14T06:00:00Z").clinic_id, "cln_02")
        with self.assertRaises(ValidationError):
            book(self.service, practitioner="prc_03", starts_at="2026-12-14T14:00:00Z")

    def test_inactive_practitioner(self):
        self.service.conn.execute("UPDATE practitioners SET active = 0 WHERE id = 'prc_01'")
        with self.assertRaises(ValidationError) as caught:
            book(self.service)
        self.assertEqual(caught.exception.code, "practitioner_inactive")

    def test_unknown_patient_type_or_practitioner(self):
        for kwargs in ({"patient": "pat_0099"}, {"practitioner": "prc_99"}, {"type_code": "MASSAGE"}):
            with self.subTest(**kwargs), self.assertRaises(NotFound):
                book(self.service, **kwargs)

    def test_unknown_channel(self):
        with self.assertRaises(ValidationError):
            book(self.service, channel="fax")

    def test_confirmation_by_sms_and_email(self):
        appt = book(self.service)
        self.assertEqual([(m.channel, m.recipient) for m in sent(self.service, "confirmation")],
                         [("sms", "+233244100201"), ("email", "abena.osei@example.org")])
        self.assertTrue(all(m.appointment_id == appt.id for m in sent(self.service, "confirmation")))

    def test_no_sms_without_opt_in(self):
        book(self.service, patient="pat_0005")
        self.assertEqual([m.channel for m in sent(self.service, "confirmation")], ["email"])

    def test_no_email_without_address(self):
        book(self.service, patient="pat_0007", practitioner="prc_05", starts_at="2026-12-14T06:00:00Z")
        self.assertEqual([m.channel for m in sent(self.service, "confirmation")], ["sms"])

    def test_refused_booking_sends_nothing(self):
        book(self.service)
        with self.assertRaises(Conflict):
            book(self.service, patient="pat_0005")
        self.assertEqual(len(sent(self.service, "confirmation")), 2)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_cancel.py <<'EOF'
import unittest

from booking.errors import Conflict, ValidationError
from tests.helpers import book, seeded, sent


class CancelTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service)

    def test_cancel_records_who_when_and_why(self):
        self.service.clock.advance(minutes=5)
        appt = self.service.cancel(self.appt.id, reason="travel plans changed", by="front_desk")
        self.assertEqual((appt.status, appt.cancelled_by, appt.cancel_reason), ("cancelled", "front_desk", "travel plans changed"))
        self.assertEqual(appt.cancelled_at, "2026-12-10T09:05:00Z")

    def test_blank_reason_is_none(self):
        self.assertIsNone(self.service.cancel(self.appt.id, reason="   ").cancel_reason)

    def test_long_reason_is_cut(self):
        self.assertEqual(len(self.service.cancel(self.appt.id, reason="x" * 500).cancel_reason), 200)

    def test_cannot_cancel_twice(self):
        self.service.cancel(self.appt.id)
        with self.assertRaises(Conflict) as caught:
            self.service.cancel(self.appt.id)
        self.assertEqual(caught.exception.code, "not_cancellable")

    def test_cannot_cancel_a_completed_visit(self):
        self.service.clock.set(self.service.now().replace(day=14, hour=10))
        self.service.complete(self.appt.id)
        with self.assertRaises(Conflict):
            self.service.cancel(self.appt.id)

    def test_unknown_canceller(self):
        with self.assertRaises(ValidationError):
            self.service.cancel(self.appt.id, by="robot")

    def test_patient_is_told(self):
        self.service.cancel(self.appt.id)
        self.assertEqual([m.channel for m in sent(self.service, "cancellation")], ["sms", "email"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_cli.py <<'EOF'
import io
import os
import tempfile
import unittest
from contextlib import redirect_stderr

from booking.cli import main
from booking.repos import appointments
from tests.helpers import MONDAY, at, book, seeded


class CliTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stderr(err):
            code = main(list(argv), out=out, service=self.service)
        return code, out.getvalue(), err.getvalue()

    def test_book(self):
        code, out, _ = self.run_cli("book", "--patient", "pat_0002", "--practitioner", "prc_03", "--at", "2026-12-14T07:30:00Z")
        self.assertEqual(code, 0)
        appt = appointments.get(self.service.conn, "apt_0001")
        self.assertEqual(out, f"booked {appt.reference} (apt_0001) at 2026-12-14T07:30:00Z\n")

    def test_book_needs_a_utc_time(self):
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            main(["book", "--patient", "pat_0002", "--practitioner", "prc_03", "--at", "2026-12-14 09:30"],
                 out=io.StringIO(), service=self.service)

    def test_conflict_exit_code(self):
        book(self.service)
        code, _, err = self.run_cli("book", "--patient", "pat_0005", "--practitioner", "prc_01", "--at", "2026-12-14T09:00:00Z")
        self.assertEqual(code, 4)
        self.assertIn("already booked", err)

    def test_not_found_exit_code(self):
        self.assertEqual(self.run_cli("cancel", "apt_0404")[0], 3)

    def test_cancel_by_reference(self):
        appt = book(self.service)
        code, out, _ = self.run_cli("cancel", appt.reference.lower(), "--reason", "phoned in")
        self.assertEqual((code, out), (0, f"cancelled {appt.reference}\n"))
        self.assertEqual(appointments.get(self.service.conn, appt.id).cancelled_by, "front_desk")

    def test_complete_and_no_show(self):
        first = book(self.service)
        second = book(self.service, starts_at="2026-12-14T10:00:00Z")
        self.service.clock.set(at("2026-12-14 11:00"))
        self.assertEqual(self.run_cli("complete", first.reference)[1], f"{first.reference} marked completed\n")
        self.assertEqual(self.run_cli("no-show", second.id)[1], f"{second.reference} marked no_show\n")

    def test_agenda(self):
        book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")
        code, out, _ = self.run_cli("agenda", "--clinic", "CPT", "--date", "2026-12-14")
        self.assertEqual(code, 0)
        self.assertTrue(out.startswith("Cape Town, Gardens: Mon 14 Dec 2026"))
        self.assertIn("Thabo Mokoena", out)

    def test_agenda_unknown_clinic(self):
        self.assertEqual(self.run_cli("agenda", "--clinic", "JNB", "--date", "2026-12-14")[0], 3)

    def test_find_patient(self):
        self.assertEqual(self.run_cli("find-patient", "kamau")[1].split()[0], "pat_0003")

    def test_reminders(self):
        book(self.service, starts_at="2026-12-14T09:30:00Z")
        outputs = []
        for hour in ("09", "10"):
            self.service.clock.set(at(f"2026-12-13 {hour}:00"))
            outputs.append(self.run_cli("reminders")[1])
        self.assertEqual(sorted(outputs), ["0 reminders sent\n", "1 reminders sent\n"])

    def test_waitlist_sweep(self):
        self.assertEqual(self.run_cli("waitlist-sweep")[1], "0 offers made\n")

    def test_export(self):
        book(self.service, starts_at="2026-12-14T09:30:00Z")
        with tempfile.TemporaryDirectory() as folder:
            code, out, _ = self.run_cli("export", "--date", MONDAY.isoformat(), "--out", folder)
            self.assertEqual(code, 0)
            self.assertEqual(out.strip(), os.path.join(folder, "baobab-visits-20261214.csv"))
            self.assertTrue(os.path.exists(out.strip()))

    def test_export_defaults_to_yesterday(self):
        with tempfile.TemporaryDirectory() as folder:
            out = self.run_cli("export", "--out", folder)[1]
        self.assertTrue(out.strip().endswith("baobab-visits-20261209.csv"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_closures.py <<'EOF'
import datetime
import unittest

from booking import closures
from booking.errors import ValidationError
from booking.seed import CLINICS
from tests.helpers import api, book, seeded

ACCRA, CAPE_TOWN = CLINICS[0], CLINICS[1]


class ClosureTest(unittest.TestCase):
    def test_christmas_everywhere(self):
        for clinic in CLINICS:
            with self.subTest(clinic=clinic.code):
                self.assertTrue(closures.is_closed(clinic, datetime.date(2026, 12, 25)))

    def test_local_holidays(self):
        reconciliation = datetime.date(2026, 12, 16)
        self.assertTrue(closures.is_closed(CAPE_TOWN, reconciliation))
        self.assertFalse(closures.is_closed(ACCRA, reconciliation))

    def test_closed_days_in_a_range(self):
        self.assertEqual(closures.closed_days(CAPE_TOWN, datetime.date(2026, 12, 1), datetime.date(2026, 12, 31)),
                         [datetime.date(2026, 12, 16), datetime.date(2026, 12, 25), datetime.date(2026, 12, 26)])

    def test_no_slots_on_a_holiday(self):
        service = seeded()
        body = api(service, "GET", "/practitioners/prc_03/slots", query={"date": "2026-12-16"})[1]
        self.assertEqual(body["slots"], [])

    def test_no_booking_on_a_holiday(self):
        service = seeded()
        with self.assertRaises(ValidationError) as caught:
            book(service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-16T08:00:00Z")
        self.assertEqual(caught.exception.code, "outside_hours")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_daily_summary.py <<'EOF'
import unittest

from booking.reports import daily_summary
from booking.repos import clinics
from tests.helpers import MONDAY, at, book, seeded


class DailySummaryTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.cpt = clinics.by_code(self.service.conn, "CPT")

    def test_counts(self):
        book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")
        book(self.service, patient="pat_0006", practitioner="prc_04", starts_at="2026-12-14T08:00:00Z")
        report = daily_summary.summary(self.service.conn, self.cpt, MONDAY)
        self.assertEqual((report["booked_today"], report["practitioners_working"], report["waiting"]), (2, 2, 0))

    def test_yesterday(self):
        appt = book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")
        self.service.clock.set(at("2026-12-14 08:00"))
        self.service.complete(appt.id)
        report = daily_summary.summary(self.service.conn, self.cpt, MONDAY.replace(day=15))
        self.assertEqual(report["yesterday"], {"completed": 1, "no_show": 0, "cancelled": 0})

    def test_waitlist_count(self):
        self.service.join_waitlist(patient_id="pat_0002", practitioner_id="prc_03", type_code="CONSULT",
                                   from_day=MONDAY, to_day=MONDAY)
        self.assertEqual(daily_summary.summary(self.service.conn, self.cpt, MONDAY)["waiting"], 1)

    def test_render(self):
        text = daily_summary.render(daily_summary.summary(self.service.conn, self.cpt, MONDAY))
        self.assertEqual(text, "CPT 2026-12-14: 0 booked today, 2 practitioners working. Yesterday: 0 seen, 0 no-shows,"
                               " 0 cancelled. 0 on the waitlist.\n")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_export.py <<'EOF'
import csv
import datetime
import io
import os
import tempfile
import unittest

from booking.export import partner
from tests.helpers import MONDAY, at, book, seeded


def parse(text):
    return list(csv.DictReader(io.StringIO(text)))


class ExportTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.a = book(self.service, starts_at="2026-12-14T09:00:00Z")
        self.b = book(self.service, patient="pat_0002", practitioner="prc_03", type_code="INITIAL",
                      starts_at="2026-12-14T07:30:00Z")
        self.c = book(self.service, patient="pat_0003", practitioner="prc_05", starts_at="2026-12-15T06:00:00Z")

    def test_one_row_per_appointment_that_day_in_start_order(self):
        rows = parse(partner.render(self.service.conn, MONDAY))
        self.assertEqual([r["reference"] for r in rows], [self.b.reference, self.a.reference])

    def test_every_status_is_exported(self):
        self.service.cancel(self.a.id, reason="ill", by="front_desk")
        self.service.clock.set(at("2026-12-14 08:30"))
        self.service.complete(self.b.id)
        rows = {r["reference"]: r for r in parse(partner.render(self.service.conn, MONDAY))}
        self.assertEqual(rows[self.a.reference]["status"], "cancelled")
        self.assertEqual(rows[self.a.reference]["cancel_reason"], "ill")
        self.assertEqual(rows[self.b.reference]["status"], "completed")

    def test_partner_numbers(self):
        row = parse(partner.render(self.service.conn, MONDAY))[0]
        self.assertEqual((row["clinic_code"], row["practice_number"], row["member_number"]),
                         ("CPT", "ZA-HPCSA-0412207", "DIS-4471902"))

    def test_missing_values_are_empty(self):
        row = parse(partner.render(self.service.conn, MONDAY + datetime.timedelta(days=1)))[0]
        self.assertEqual((row["member_number"], row["cancelled_at"]), ("", ""))

    def test_timestamps_are_utc(self):
        row = parse(partner.render(self.service.conn, MONDAY))[0]
        self.assertEqual((row["starts_at"], row["created_at"]), ("2026-12-14T07:30:00Z", "2026-12-10T09:00:00Z"))
        self.assertEqual((row["type_code"], row["duration_minutes"]), ("INITIAL", "45"))

    def test_crlf_line_endings(self):
        text = partner.render(self.service.conn, MONDAY)
        self.assertEqual(text.count("\r\n"), 3)

    def test_empty_day_has_only_the_header(self):
        self.assertEqual(partner.render(self.service.conn, MONDAY - datetime.timedelta(days=1)).count("\r\n"), 1)

    def test_write(self):
        with tempfile.TemporaryDirectory() as folder:
            path = partner.write(self.service.conn, MONDAY, folder)
            self.assertEqual(os.path.basename(path), "baobab-visits-20261214.csv")
            with open(path, newline="") as f:
                self.assertEqual(len(parse(f.read())), 2)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_hours.py <<'EOF'
import datetime
import unittest

from booking.repos import clinics, practitioners
from booking.scheduling import hours
from tests.helpers import MONDAY, at, seeded


class HoursTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.conn = self.service.conn

    def who(self, practitioner_id):
        practitioner = practitioners.get(self.conn, practitioner_id)
        return practitioner, clinics.get(self.conn, practitioner.clinic_id)

    def test_accra_window_is_utc(self):
        self.assertEqual(hours.window(self.conn, *self.who("prc_01"), MONDAY), (at("2026-12-14 08:00"), at("2026-12-14 16:00")))

    def test_cape_town_window_is_two_hours_earlier_in_utc(self):
        self.assertEqual(hours.window(self.conn, *self.who("prc_03"), MONDAY), (at("2026-12-14 06:00"), at("2026-12-14 14:00")))

    def test_port_louis_window(self):
        self.assertEqual(hours.window(self.conn, *self.who("prc_06"), MONDAY), (at("2026-12-14 04:30"), at("2026-12-14 11:30")))

    def test_day_off(self):
        self.assertIsNone(hours.window(self.conn, *self.who("prc_01"), MONDAY + datetime.timedelta(days=6)))

    def test_saturday_hours(self):
        saturday = MONDAY + datetime.timedelta(days=5)
        self.assertEqual(hours.window(self.conn, *self.who("prc_04"), saturday), (at("2026-12-19 07:00"), at("2026-12-19 10:00")))

    def test_fits_inside(self):
        self.assertTrue(hours.fits(self.conn, *self.who("prc_03"), at("2026-12-14 13:30"), 30))

    def test_does_not_fit_past_closing(self):
        self.assertFalse(hours.fits(self.conn, *self.who("prc_03"), at("2026-12-14 13:30"), 45))

    def test_does_not_fit_before_opening(self):
        self.assertFalse(hours.fits(self.conn, *self.who("prc_03"), at("2026-12-14 05:45"), 15))

    def test_local_day(self):
        _, port_louis = self.who("prc_06")
        self.assertEqual(hours.local_day(port_louis, at("2026-12-14 21:00")), datetime.date(2026, 12, 15))

    def test_on_grid(self):
        _, clinic = self.who("prc_06")
        self.assertTrue(hours.on_grid(clinic, at("2026-12-14 04:45")))
        self.assertFalse(hours.on_grid(clinic, at("2026-12-14 04:50")))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_http.py <<'EOF'
import io
import json
import unittest

from booking.http import make_app
from tests.helpers import seeded


def call(app, method, path, body=None, query=""):
    raw = json.dumps(body).encode() if body is not None else b""
    environ = {"REQUEST_METHOD": method, "PATH_INFO": path, "QUERY_STRING": query, "CONTENT_LENGTH": str(len(raw)),
               "wsgi.input": io.BytesIO(raw)}
    seen = {}

    def start_response(status, headers):
        seen["status"], seen["headers"] = status, dict(headers)

    payload = b"".join(app(environ, start_response))
    return seen["status"], seen["headers"], json.loads(payload)


class HttpTest(unittest.TestCase):
    def setUp(self):
        self.app = make_app(seeded())

    def test_get(self):
        status, headers, body = call(self.app, "GET", "/clinics/cln_03")
        self.assertEqual((status, headers["Content-Type"], body["code"]), ("200 OK", "application/json", "NBO"))

    def test_query_string(self):
        status, _, body = call(self.app, "GET", "/practitioners/prc_01/slots", query="date=2026-12-14&type=INITIAL")
        self.assertEqual((status, body["type"]), ("200 OK", "INITIAL"))

    def test_post(self):
        status, _, body = call(self.app, "POST", "/appointments", {"patient_id": "pat_0001", "practitioner_id": "prc_01",
                                                                   "starts_at": "2026-12-14T09:00:00Z"})
        self.assertEqual((status, body["status"]), ("201 Created", "booked"))

    def test_bad_json(self):
        environ = {"REQUEST_METHOD": "POST", "PATH_INFO": "/appointments", "CONTENT_LENGTH": "3",
                   "wsgi.input": io.BytesIO(b"{x}")}
        seen = {}
        body = json.loads(b"".join(self.app(environ, lambda s, h: seen.update(status=s))))
        self.assertEqual((seen["status"], body["error"]["code"]), ("400 Bad Request", "invalid_json"))

    def test_body_must_be_an_object(self):
        status, _, body = call(self.app, "POST", "/appointments", [1, 2])
        self.assertEqual((status, body["error"]["code"]), ("400 Bad Request", "invalid_json"))

    def test_too_large(self):
        environ = {"REQUEST_METHOD": "POST", "PATH_INFO": "/patients", "CONTENT_LENGTH": str(10 ** 6),
                   "wsgi.input": io.BytesIO(b"")}
        seen = {}
        self.app(environ, lambda s, h: seen.update(status=s))
        self.assertEqual(seen["status"], "413 Payload Too Large")

    def test_not_found(self):
        self.assertEqual(call(self.app, "GET", "/nope")[0], "404 Not Found")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_ids.py <<'EOF'
import unittest

from booking import ids
from tests.helpers import seeded


class ReferenceTest(unittest.TestCase):
    def test_format(self):
        ref = ids.reference_for(1)
        self.assertTrue(ref.startswith("BK-"))
        self.assertEqual(len(ref), 9)

    def test_alphabet_has_no_lookalikes(self):
        for letter in "01OI":
            self.assertNotIn(letter, ids.ALPHABET)

    def test_references_are_unique(self):
        refs = {ids.reference_for(n) for n in range(1, 20001)}
        self.assertEqual(len(refs), 20000)

    def test_references_are_stable(self):
        self.assertEqual(ids.reference_for(42), ids.reference_for(42))

    def test_neighbours_do_not_look_sequential(self):
        self.assertNotEqual(ids.reference_for(1)[3:5], ids.reference_for(2)[3:5])

    def test_is_reference(self):
        self.assertTrue(ids.is_reference(ids.reference_for(7)))
        self.assertFalse(ids.is_reference("BK-0O1I23"))
        self.assertFalse(ids.is_reference("apt_0001"))
        self.assertFalse(ids.is_reference(None))


class NextIdTest(unittest.TestCase):
    def test_counts_rows(self):
        service = seeded()
        self.assertEqual(ids.next_id(service.conn, "pat", "patients"), "pat_0009")

    def test_empty_table(self):
        service = seeded()
        self.assertEqual(ids.next_id(service.conn, "wl", "waitlist"), "wl_0001")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_migrations.py <<'EOF'
import unittest

from booking.db import connect
from booking.migrations import MIGRATIONS, applied, migrate


def columns(conn, table):
    return [row["name"] for row in conn.execute(f"PRAGMA table_info({table})")]


class MigrationTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect()

    def test_applies_all_in_order(self):
        self.assertEqual(migrate(self.conn), [m.VERSION for m in MIGRATIONS])
        self.assertEqual(sorted(applied(self.conn)), [m.VERSION for m in MIGRATIONS])

    def test_second_run_does_nothing(self):
        migrate(self.conn)
        self.assertEqual(migrate(self.conn), [])

    def test_versions_are_unique_and_increasing(self):
        versions = [m.VERSION for m in MIGRATIONS]
        self.assertEqual(versions, sorted(set(versions)))

    def test_appointment_types_are_seeded(self):
        migrate(self.conn)
        codes = [r["code"] for r in self.conn.execute("SELECT code FROM appointment_types ORDER BY code")]
        self.assertEqual(codes, ["CONSULT", "FOLLOWUP", "INITIAL", "VACCINE", "YELLOW"])

    def test_appointments_gain_type_duration_and_cancelled_by(self):
        migrate(self.conn)
        for name in ("type_code", "duration_minutes", "cancelled_by"):
            self.assertIn(name, columns(self.conn, "appointments"))

    def test_existing_appointments_become_30_minute_consultations(self):
        from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types
        for module in (m0001_initial, m0002_waitlist):
            module.apply(self.conn)
        self.conn.execute("INSERT INTO clinics VALUES ('cln_01', 'ACC', 'A', 'a', '+1', 0, 'GMT')")
        self.conn.execute("INSERT INTO practitioners VALUES ('prc_01', 'cln_01', 'K', 'Dr', 'X', 1)")
        self.conn.execute("INSERT INTO patients VALUES ('pat_0001', 'P', '+233200000000', '', 1, NULL, 't')")
        self.conn.execute("INSERT INTO appointments (id, reference, patient_id, practitioner_id, clinic_id, starts_at,"
                          " created_at) VALUES ('apt_0001', 'BK-AAAAAA', 'pat_0001', 'prc_01', 'cln_01', 's', 'c')")
        m0003_appointment_types.apply(self.conn)
        row = self.conn.execute("SELECT type_code, duration_minutes FROM appointments").fetchone()
        self.assertEqual((row["type_code"], row["duration_minutes"]), ("CONSULT", 30))

    def test_earlier_cancellations_are_marked_front_desk(self):
        from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies
        for module in (m0001_initial, m0002_waitlist, m0003_appointment_types):
            module.apply(self.conn)
        self.conn.execute("INSERT INTO clinics VALUES ('cln_01', 'ACC', 'A', 'a', '+1', 0, 'GMT')")
        self.conn.execute("INSERT INTO practitioners VALUES ('prc_01', 'cln_01', 'K', 'Dr', 'X', 1)")
        self.conn.execute("INSERT INTO patients VALUES ('pat_0001', 'P', '+233200000000', '', 1, NULL, 't')")
        self.conn.execute("INSERT INTO appointments (id, reference, patient_id, practitioner_id, clinic_id, starts_at,"
                          " status, created_at) VALUES ('apt_0001', 'BK-AAAAAA', 'pat_0001', 'prc_01', 'cln_01', 's',"
                          " 'cancelled', 'c')")
        m0004_sms_replies.apply(self.conn)
        self.assertEqual(self.conn.execute("SELECT cancelled_by FROM appointments").fetchone()[0], "front_desk")

    def test_inbound_sms_table(self):
        migrate(self.conn)
        self.assertEqual(columns(self.conn, "sms_inbound"), ["provider_id", "sender", "text", "received_at", "outcome"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_models.py <<'EOF'
import dataclasses
import datetime
import unittest

from booking.models import Appointment, Practitioner
from booking.seed import CLINICS


class ClinicTimeTest(unittest.TestCase):
    def test_local_adds_the_offset(self):
        cape_town = CLINICS[1]
        self.assertEqual(cape_town.local(datetime.datetime(2026, 12, 14, 7, 30)), datetime.datetime(2026, 12, 14, 9, 30))

    def test_to_utc_reverses_local(self):
        for clinic in CLINICS:
            moment = datetime.datetime(2026, 12, 14, 23, 45)
            with self.subTest(clinic=clinic.code):
                self.assertEqual(clinic.to_utc(clinic.local(moment)), moment)

    def test_local_can_cross_midnight(self):
        port_louis = CLINICS[3]
        self.assertEqual(port_louis.local(datetime.datetime(2026, 12, 14, 22, 0)), datetime.datetime(2026, 12, 15, 2, 0))

    def test_accra_is_utc(self):
        moment = datetime.datetime(2026, 12, 14, 9, 0)
        self.assertEqual(CLINICS[0].local(moment), moment)


class ModelTest(unittest.TestCase):
    def test_display_name(self):
        self.assertEqual(Practitioner("prc_9", "cln_01", "Ama Owusu", "Nurse", "X").display_name, "Nurse Ama Owusu")

    def test_models_are_frozen(self):
        appt = Appointment("apt_0001", "BK-AAAAAA", "pat_0001", "prc_01", "cln_01", "CONSULT", "2026-12-14T09:00:00Z",
                           30, "booked", "2026-12-10T09:00:00Z")
        with self.assertRaises(dataclasses.FrozenInstanceError):
            appt.status = "cancelled"
        self.assertEqual(dataclasses.replace(appt, status="cancelled").status, "cancelled")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_notifications.py <<'EOF'
import unittest

from booking.notifications import templates
from booking.views import appointment_view
from tests.helpers import book, seeded, sent


class TemplateTest(unittest.TestCase):
    FIELDS = dict(sender="BAOBAB", type_name="Travel consultation", practitioner="Dr Pieter Botha", day="Mon 14 Dec",
                  time="07:30", clinic="Cape Town, Gardens", reference="BK-7Q4K2M", hold=2, patient="Thabo Mokoena",
                  minutes=30, address="4 Kloof Street", clinic_phone="+27214000222")

    def test_every_sms_fits_one_segment(self):
        for kind in templates.SMS:
            with self.subTest(kind=kind):
                self.assertLessEqual(len(templates.render_sms(kind, **self.FIELDS)), templates.SMS_LIMIT)

    def test_long_sms_is_cut_to_one_segment(self):
        body = templates.render_sms("confirmation", **dict(self.FIELDS, clinic="x" * 200))
        self.assertEqual(len(body), templates.SMS_LIMIT)
        self.assertTrue(body.endswith("…"))

    def test_confirmation_sms_tells_how_to_cancel(self):
        self.assertIn("Reply CANCEL BK-7Q4K2M", templates.render_sms("confirmation", **self.FIELDS))

    def test_email_has_subject_and_body(self):
        subject, body = templates.render_email("reminder", **self.FIELDS)
        self.assertTrue(subject.startswith("Reminder"))
        self.assertIn("Dear Thabo Mokoena", body)

    def test_every_kind_has_an_email(self):
        self.assertEqual(set(templates.EMAIL_SUBJECTS), set(templates.EMAIL_BODIES))
        self.assertLessEqual(set(templates.EMAIL_SUBJECTS), set(templates.SMS))


class ViewTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_view_of_a_cape_town_appointment(self):
        appt = book(self.service, patient="pat_0002", practitioner="prc_03", type_code="INITIAL",
                    starts_at="2026-12-14T07:30:00Z")
        view = appointment_view(self.service.conn, appt)
        self.assertEqual((view["day"], view["time"], view["until"]), ("Mon 14 Dec", "07:30", "08:15"))
        self.assertEqual((view["practitioner"], view["clinic"], view["type_name"]),
                         ("Dr Pieter Botha", "Cape Town, Gardens", "Initial travel-health assessment"))


class PatientMessagesTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")

    def test_confirmation_sms(self):
        sms = sent(self.service, "confirmation", "sms")[0]
        self.assertEqual(sms.recipient, "+27821000302")
        self.assertEqual(sms.body, f"BAOBAB: Travel consultation with Dr Pieter Botha on Mon 14 Dec at 07:30 UTC,"
                                   f" Cape Town, Gardens. Reply CANCEL {self.appt.reference} to cancel.")

    def test_confirmation_email(self):
        email = sent(self.service, "confirmation", "email")[0]
        self.assertEqual(email.subject, "Your appointment on Mon 14 Dec at 07:30 UTC")
        self.assertIn("4 Kloof Street, Gardens, Cape Town", email.body)
        self.assertIn("(30 minutes)", email.body)

    def test_cancellation_sms(self):
        self.service.cancel(self.appt.id)
        self.assertIn("Mon 14 Dec at 07:30 UTC is cancelled", sent(self.service, "cancellation", "sms")[0].body)

    def test_sender_setting(self):
        service = seeded(sms_sender="BAOBABCPT")
        book(service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T07:30:00Z")
        self.assertTrue(sent(service, "confirmation", "sms")[0].body.startswith("BAOBABCPT: "))

    def test_messages_are_stamped(self):
        self.assertEqual({m.created_at for m in sent(self.service)}, {"2026-12-10T09:00:00Z"})


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_registration.py <<'EOF'
import unittest

from booking.errors import Conflict, ValidationError
from booking.registration import register
from tests.helpers import seeded


class RegistrationTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_register(self):
        patient = register(self.service, name="  Naledi Khumalo ", phone="+27829990001")
        self.assertEqual((patient.id, patient.name, patient.email, patient.sms_opt_in), ("pat_0009", "Naledi Khumalo", "", True))

    def test_phone_must_be_international(self):
        for phone in ("0829990001", "+0829990001", "+27 82 999 0001", ""):
            with self.subTest(phone=phone), self.assertRaises(ValidationError):
                register(self.service, name="N", phone=phone)

    def test_email_is_checked(self):
        with self.assertRaises(ValidationError):
            register(self.service, name="N", phone="+27829990001", email="not-an-email")

    def test_name_is_required(self):
        with self.assertRaises(ValidationError):
            register(self.service, name="  ", phone="+27829990001")

    def test_one_patient_per_phone(self):
        with self.assertRaises(Conflict):
            register(self.service, name="N", phone="+233244100201")

    def test_blank_member_number_is_none(self):
        self.assertIsNone(register(self.service, name="N", phone="+27829990001", member_number=" ").member_number)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_reminders.py <<'EOF'
import unittest

from tests.helpers import at, book, seeded, sent


def hourly(service, day, first, last):
    """Run the reminders as cron does, at minute 0 of each hour from `first` to `last`. Returns who was reminded."""
    reminded = []
    for hour in range(first, last + 1):
        service.clock.set(at(f"{day} {hour:02d}:00"))
        reminded += [a.id for a in service.send_reminders()]
    return reminded


class ReminderTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded(now=at("2026-12-11 09:00"))

    def test_reminds_a_day_ahead(self):
        appt = book(self.service, starts_at="2026-12-14T09:30:00Z")
        self.assertEqual(hourly(self.service, "2026-12-13", 6, 12), [appt.id])
        self.assertEqual([m.channel for m in sent(self.service, "reminder")], ["sms", "email"])

    def test_not_too_early(self):
        book(self.service, starts_at="2026-12-14T15:00:00Z")
        self.service.clock.set(at("2026-12-13 09:00"))
        self.assertEqual(self.service.send_reminders(), [])

    def test_hourly_runs_remind_each_appointment(self):
        first = book(self.service, starts_at="2026-12-14T09:00:00Z")
        second = book(self.service, starts_at="2026-12-14T10:45:00Z")
        self.assertEqual(hourly(self.service, "2026-12-13", 8, 12), [first.id, second.id])

    def test_cancelled_appointments_are_not_reminded(self):
        appt = book(self.service, starts_at="2026-12-14T09:30:00Z")
        self.service.cancel(appt.id)
        self.assertEqual(hourly(self.service, "2026-12-13", 6, 12), [])

    def test_reminder_text(self):
        book(self.service, starts_at="2026-12-14T09:30:00Z")
        hourly(self.service, "2026-12-13", 6, 12)
        sms = sent(self.service, "reminder", "sms")[0]
        self.assertIn("reminder", sms.body)
        self.assertIn("Mon 14 Dec at 09:30", sms.body)

    def test_reminder_hours_setting(self):
        service = seeded(now=at("2026-12-11 09:00"), reminder_hours=48)
        appt = book(service, starts_at="2026-12-14T09:30:00Z")
        self.assertEqual(hourly(service, "2026-12-12", 6, 12), [appt.id])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_reports.py <<'EOF'
import unittest

from booking.repos import clinics
from booking.reports import attendance, utilisation
from tests.helpers import MONDAY, at, book, seeded


class UtilisationTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.cpt = clinics.by_code(self.service.conn, "CPT")

    def test_empty_day(self):
        rows = utilisation.for_clinic(self.service.conn, self.cpt, MONDAY)
        self.assertEqual([(r["practitioner_id"], r["working_minutes"], r["booked_minutes"]) for r in rows],
                         [("prc_03", 480, 0), ("prc_04", 480, 0)])

    def test_booked_minutes(self):
        book(self.service, patient="pat_0002", practitioner="prc_03", type_code="INITIAL", starts_at="2026-12-14T06:00:00Z")
        book(self.service, patient="pat_0006", practitioner="prc_03", starts_at="2026-12-14T08:00:00Z")
        row = utilisation.for_clinic(self.service.conn, self.cpt, MONDAY)[0]
        self.assertEqual((row["booked_minutes"], row["appointments"], row["utilisation"]), (75, 2, "0.16"))

    def test_cancelled_do_not_count(self):
        appt = book(self.service, patient="pat_0002", practitioner="prc_03", starts_at="2026-12-14T06:00:00Z")
        self.service.cancel(appt.id)
        self.assertEqual(utilisation.for_clinic(self.service.conn, self.cpt, MONDAY)[0]["booked_minutes"], 0)

    def test_day_off(self):
        sunday = at("2026-12-13 00:00").date()
        self.assertEqual(utilisation.for_clinic(self.service.conn, self.cpt, sunday)[0]["utilisation"], "0.00")


class AttendanceReportTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appts = [book(self.service, starts_at=f"2026-12-14T{h:02d}:00:00Z") for h in (9, 10, 11, 12)]

    def report(self):
        return attendance.by_clinic(self.service.conn, "2026-12-14T00:00:00Z", "2026-12-15T00:00:00Z", 12)

    def test_counts(self):
        self.service.cancel(self.appts[0].id)
        self.service.clock.set(at("2026-12-14 12:30"))
        self.service.complete(self.appts[1].id)
        self.service.complete(self.appts[2].id)
        self.service.no_show(self.appts[3].id)
        row = self.report()[0]
        self.assertEqual((row["completed"], row["no_show"], row["cancelled"], row["no_show_rate"]), (2, 1, 1, "0.33"))

    def test_late_cancellations(self):
        self.service.cancel(self.appts[0].id)
        self.service.clock.set(at("2026-12-14 08:00"))
        self.service.cancel(self.appts[1].id)
        row = self.report()[0]
        self.assertEqual((row["cancelled"], row["late_cancelled"]), (2, 1))

    def test_no_attended_visits(self):
        self.assertEqual(self.report()[0]["no_show_rate"], "0.00")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_repos.py <<'EOF'
import unittest

from booking.errors import NotFound
from booking.repos import appointment_types, appointments, clinics, jobs, patients, practitioners, sms_inbound
from tests.helpers import book, seeded


class ClinicRepoTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_all_clinics(self):
        self.assertEqual([c.code for c in clinics.all_clinics(self.service.conn)], ["ACC", "CPT", "NBO", "MRU"])

    def test_by_code_ignores_case(self):
        self.assertEqual(clinics.by_code(self.service.conn, "cpt").id, "cln_02")

    def test_missing_clinic(self):
        with self.assertRaises(NotFound):
            clinics.get(self.service.conn, "cln_99")


class PractitionerRepoTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_for_clinic(self):
        self.assertEqual([p.id for p in practitioners.for_clinic(self.service.conn, "cln_02")], ["prc_03", "prc_04"])

    def test_inactive_are_left_out(self):
        self.service.conn.execute("UPDATE practitioners SET active = 0 WHERE id = 'prc_04'")
        self.assertEqual([p.id for p in practitioners.for_clinic(self.service.conn, "cln_02")], ["prc_03"])
        self.assertFalse(practitioners.get(self.service.conn, "prc_04").active)

    def test_hours(self):
        week = practitioners.hours(self.service.conn, "prc_04")
        self.assertEqual([h.weekday for h in week], [0, 1, 2, 3, 4, 5])
        self.assertEqual((week[5].opens, week[5].closes), ("09:00", "12:00"))

    def test_no_hours_on_sunday(self):
        self.assertIsNone(practitioners.hours_on(self.service.conn, "prc_01", 6))


class PatientRepoTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_get(self):
        patient = patients.get(self.service.conn, "pat_0005")
        self.assertEqual(patient.name, "Kofi Boateng")
        self.assertIs(patient.sms_opt_in, False)

    def test_by_phone(self):
        self.assertEqual(patients.by_phone(self.service.conn, "+254711000403").id, "pat_0003")
        self.assertIsNone(patients.by_phone(self.service.conn, "+1000"))

    def test_search_by_name_or_phone(self):
        self.assertEqual([p.id for p in patients.search(self.service.conn, "osei")], ["pat_0001"])
        self.assertEqual([p.id for p in patients.search(self.service.conn, "+2547")], ["pat_0007", "pat_0003"])


class AppointmentRepoTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service)

    def test_get_and_by_reference(self):
        self.assertEqual(appointments.by_reference(self.service.conn, self.appt.reference), self.appt)

    def test_taken_at(self):
        self.assertEqual(appointments.taken_at(self.service.conn, "prc_01", "2026-12-14T09:00:00Z"), self.appt)
        self.assertIsNone(appointments.taken_at(self.service.conn, "prc_02", "2026-12-14T09:00:00Z"))

    def test_cancelled_are_not_taken(self):
        self.service.cancel(self.appt.id)
        self.assertIsNone(appointments.taken_at(self.service.conn, "prc_01", "2026-12-14T09:00:00Z"))

    def test_booked_between_is_half_open(self):
        found = appointments.booked_between(self.service.conn, "prc_01", "2026-12-14T08:00:00Z", "2026-12-14T09:00:00Z")
        self.assertEqual(found, [])
        found = appointments.booked_between(self.service.conn, "prc_01", "2026-12-14T09:00:00Z", "2026-12-14T09:00:01Z")
        self.assertEqual(found, [self.appt])

    def test_for_patient_newest_first(self):
        later = book(self.service, starts_at="2026-12-15T09:00:00Z")
        self.assertEqual([a.id for a in appointments.for_patient(self.service.conn, "pat_0001")], [later.id, self.appt.id])


class SmallReposTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def test_appointment_types(self):
        self.assertEqual(appointment_types.get(self.service.conn, "INITIAL").minutes, 45)
        with self.assertRaises(NotFound):
            appointment_types.get(self.service.conn, "MASSAGE")

    def test_job_marks(self):
        self.assertEqual(jobs.mark(self.service.conn, "x", "default"), "default")
        jobs.set_mark(self.service.conn, "x", "a")
        jobs.set_mark(self.service.conn, "x", "b")
        self.assertEqual(jobs.mark(self.service.conn, "x", "default"), "b")

    def test_sms_inbound_seen(self):
        self.assertIsNone(sms_inbound.seen(self.service.conn, "ksm_1"))
        sms_inbound.record(self.service.conn, "ksm_1", "+27", "hi", "2026-12-10 09:00:00", "unrecognised")
        self.assertEqual(sms_inbound.seen(self.service.conn, "ksm_1"), "unrecognised")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_reschedule.py <<'EOF'
import unittest

from booking.errors import Conflict
from booking.repos import appointments
from tests.helpers import book, seeded


class RescheduleTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service, type_code="INITIAL")

    def test_moves_to_a_new_time(self):
        new = self.service.reschedule(self.appt.id, "2026-12-15T10:00:00Z")
        self.assertEqual((new.starts_at, new.type_code, new.patient_id), ("2026-12-15T10:00:00Z", "INITIAL", "pat_0001"))
        old = appointments.get(self.service.conn, self.appt.id)
        self.assertEqual((old.status, old.cancel_reason), ("cancelled", "moved"))

    def test_new_reference(self):
        self.assertNotEqual(self.service.reschedule(self.appt.id, "2026-12-15T10:00:00Z").reference, self.appt.reference)

    def test_refused_move_keeps_the_old_time(self):
        book(self.service, patient="pat_0005", starts_at="2026-12-15T10:00:00Z")
        with self.assertRaises(Conflict):
            self.service.reschedule(self.appt.id, "2026-12-15T10:00:00Z")
        self.assertEqual(appointments.get(self.service.conn, self.appt.id).status, "booked")

    def test_patient_moves_from_the_app(self):
        self.service.reschedule(self.appt.id, "2026-12-15T10:00:00Z", by="patient_app")
        self.assertEqual(appointments.get(self.service.conn, self.appt.id).cancelled_by, "patient_app")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_sender.py <<'EOF'
import unittest

from booking.notifications.sender import DeliveryFailed, deliver
from tests.helpers import book, seeded


class Transport:
    def __init__(self, fail_on=()):
        self.seen, self.fail_on = [], set(fail_on)

    def __call__(self, message):
        if message.id in self.fail_on:
            self.fail_on.discard(message.id)
            raise DeliveryFailed("provider busy")
        self.seen.append(message.id)


class SenderTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        book(self.service)  # msg_0001 sms, msg_0002 email
        book(self.service, patient="pat_0005", starts_at="2026-12-14T10:00:00Z")  # msg_0003 email only

    def test_routes_by_channel(self):
        sms, mail = Transport(), Transport()
        self.assertEqual(deliver(self.service, sms=sms, mail=mail), ["msg_0001", "msg_0002", "msg_0003"])
        self.assertEqual((sms.seen, mail.seen), (["msg_0001"], ["msg_0002", "msg_0003"]))

    def test_each_message_once(self):
        sms, mail = Transport(), Transport()
        deliver(self.service, sms=sms, mail=mail)
        self.assertEqual(deliver(self.service, sms=sms, mail=mail), [])

    def test_failure_stops_the_batch_and_is_retried(self):
        sms, mail = Transport(), Transport(fail_on={"msg_0002"})
        self.assertEqual(deliver(self.service, sms=sms, mail=mail), ["msg_0001"])
        self.assertEqual(deliver(self.service, sms=sms, mail=mail), ["msg_0002", "msg_0003"])

    def test_new_messages_are_picked_up(self):
        sms, mail = Transport(), Transport()
        deliver(self.service, sms=sms, mail=mail)
        book(self.service, starts_at="2026-12-14T11:00:00Z")
        self.assertEqual(deliver(self.service, sms=sms, mail=mail), ["msg_0004", "msg_0005"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_slots.py <<'EOF'
import unittest

from booking.repos import appointment_types, clinics, practitioners
from booking.scheduling import slots
from booking.timefmt import stamp
from tests.helpers import MONDAY, at, book, seeded


class SlotsTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.conn = self.service.conn

    def free(self, practitioner_id, code="CONSULT", day=MONDAY):
        practitioner = practitioners.get(self.conn, practitioner_id)
        clinic = clinics.get(self.conn, practitioner.clinic_id)
        kind = appointment_types.get(self.conn, code)
        return [stamp(s) for s in slots.available(self.conn, practitioner, clinic, day, kind, self.service.now())]

    def test_fifteen_minute_grid(self):
        found = self.free("prc_01")
        self.assertEqual(found[:3], ["2026-12-14T08:00:00Z", "2026-12-14T08:15:00Z", "2026-12-14T08:30:00Z"])

    def test_last_slot_ends_at_closing(self):
        self.assertEqual(self.free("prc_01")[-1], "2026-12-14T15:30:00Z")
        self.assertEqual(self.free("prc_01", "INITIAL")[-1], "2026-12-14T15:15:00Z")
        self.assertEqual(self.free("prc_01", "VACCINE")[-1], "2026-12-14T15:45:00Z")

    def test_slot_count(self):
        self.assertEqual(len(self.free("prc_01")), 31)

    def test_cape_town_slots_are_in_utc(self):
        found = self.free("prc_03")
        self.assertEqual((found[0], found[-1]), ("2026-12-14T06:00:00Z", "2026-12-14T13:30:00Z"))

    def test_nairobi_slots_are_in_utc(self):
        self.assertEqual(self.free("prc_05")[0], "2026-12-14T05:00:00Z")

    def test_booked_start_is_not_free(self):
        book(self.service, starts_at="2026-12-14T10:00:00Z")
        self.assertNotIn("2026-12-14T10:00:00Z", self.free("prc_01"))
        self.assertIn("2026-12-14T10:30:00Z", self.free("prc_01"))

    def test_cancelled_start_is_free_again(self):
        appt = book(self.service, starts_at="2026-12-14T10:00:00Z")
        self.service.cancel(appt.id)
        self.assertIn("2026-12-14T10:00:00Z", self.free("prc_01"))

    def test_other_practitioners_bookings_do_not_count(self):
        book(self.service, practitioner="prc_02", starts_at="2026-12-14T10:00:00Z")
        self.assertIn("2026-12-14T10:00:00Z", self.free("prc_01"))

    def test_no_slots_on_a_day_off(self):
        self.assertEqual(self.free("prc_01", day=at("2026-12-20 00:00").date()), [])

    def test_past_slots_are_not_offered(self):
        self.service.clock.set(at("2026-12-14 11:10"))
        self.assertEqual(self.free("prc_01")[0], "2026-12-14T11:15:00Z")

    def test_first_free(self):
        practitioner = practitioners.get(self.conn, "prc_01")
        clinic = clinics.get(self.conn, "cln_01")
        kind = appointment_types.get(self.conn, "CONSULT")
        sunday = at("2026-12-13 00:00").date()
        self.assertEqual(slots.first_free(self.conn, practitioner, clinic, [sunday, MONDAY], kind, self.service.now()),
                         at("2026-12-14 08:00"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_sms_inbound.py <<'EOF'
import unittest

from booking.repos import appointments
from tests.helpers import api, book, seeded, sent


class InboundSmsTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.appt = book(self.service, patient="pat_0003", practitioner="prc_05", starts_at="2026-12-15T07:00:00Z")

    def reply(self, text, sender="+254711000403", provider_id="ksm_0001", received_at="2026-12-10 08:59:40"):
        return self.service.receive_sms({"id": provider_id, "from": sender, "text": text, "received_at": received_at})

    def test_cancel_by_reply(self):
        self.assertEqual(self.reply(f"CANCEL {self.appt.reference}"), "cancelled")
        appt = appointments.get(self.service.conn, self.appt.id)
        self.assertEqual((appt.status, appt.cancelled_by), ("cancelled", "sms"))

    def test_any_case_and_spacing(self):
        self.assertEqual(self.reply(f"  cancel   {self.appt.reference.lower()} "), "cancelled")

    def test_trailing_full_stop(self):
        self.assertEqual(self.reply(f"Cancel {self.appt.reference}."), "cancelled")

    def test_patient_is_told(self):
        self.reply(f"CANCEL {self.appt.reference}")
        self.assertEqual([m.channel for m in sent(self.service, "cancellation")], ["sms", "email"])

    def test_wrong_sender_is_ignored(self):
        self.assertEqual(self.reply(f"CANCEL {self.appt.reference}", sender="+27820000000"), "wrong_sender")
        self.assertEqual(appointments.get(self.service.conn, self.appt.id).status, "booked")

    def test_unknown_reference_gets_help(self):
        self.assertEqual(self.reply("CANCEL BK-ZZZZZZ"), "unknown_reference")
        self.assertEqual(len(sent(self.service, "help")), 1)

    def test_anything_else_gets_help(self):
        self.assertEqual(self.reply("what time is my appointment?"), "unrecognised")
        self.assertIn("CANCEL BK-", sent(self.service, "help")[0].body)

    def test_already_cancelled(self):
        self.service.cancel(self.appt.id)
        self.assertEqual(self.reply(f"CANCEL {self.appt.reference}"), "not_booked")

    def test_redelivery_is_applied_once(self):
        self.reply(f"CANCEL {self.appt.reference}")
        self.assertEqual(self.reply(f"CANCEL {self.appt.reference}"), "cancelled")
        self.assertEqual(len(sent(self.service, "cancellation")), 2)

    def test_webhook(self):
        status, body = api(self.service, "POST", "/sms/inbound", {"id": "ksm_9", "from": "+254711000403", "to": "BAOBAB",
                                                                  "text": f"CANCEL {self.appt.reference}",
                                                                  "received_at": "2026-12-10 08:59:40"})
        self.assertEqual((status, body), (200, {"id": "ksm_9", "outcome": "cancelled"}))

    def test_webhook_needs_every_field(self):
        status, body = api(self.service, "POST", "/sms/inbound", {"id": "ksm_9", "from": "+254711000403", "text": "hi"})
        self.assertEqual((status, body["error"]["code"]), (400, "missing_field"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_timefmt.py <<'EOF'
import datetime
import unittest

from booking import timefmt


class StampTest(unittest.TestCase):
    def test_stamp_is_utc_with_z(self):
        self.assertEqual(timefmt.stamp(datetime.datetime(2026, 12, 14, 7, 30)), "2026-12-14T07:30:00Z")

    def test_stamp_drops_fractions(self):
        self.assertEqual(timefmt.stamp(datetime.datetime(2026, 12, 14, 7, 30, 5, 900)), "2026-12-14T07:30:05Z")

    def test_parse_round_trips(self):
        moment = datetime.datetime(2026, 1, 2, 3, 4, 5)
        self.assertEqual(timefmt.parse_stamp(timefmt.stamp(moment)), moment)

    def test_parse_refuses_other_forms(self):
        for text in ("2026-12-14 07:30:00", "2026-12-14T07:30:00", "2026-12-14T07:30:00+00:00", "14/12/2026"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                timefmt.parse_stamp(text)

    def test_is_stamp(self):
        self.assertTrue(timefmt.is_stamp("2026-12-14T07:30:00Z"))
        self.assertFalse(timefmt.is_stamp("2026-12-14"))
        self.assertFalse(timefmt.is_stamp(None))

    def test_stamps_sort_as_text(self):
        moments = [datetime.datetime(2026, 12, d, h) for d in (9, 10, 11) for h in (0, 9, 23)]
        self.assertEqual(sorted(timefmt.stamp(m) for m in reversed(moments)), [timefmt.stamp(m) for m in moments])


class DisplayTest(unittest.TestCase):
    def test_spoken_day(self):
        self.assertEqual(timefmt.spoken_day(datetime.datetime(2026, 12, 14, 7, 30)), "Mon 14 Dec")

    def test_clock(self):
        self.assertEqual(timefmt.clock(datetime.datetime(2026, 12, 14, 7, 5)), "07:05")

    def test_day_start(self):
        self.assertEqual(timefmt.day_start(datetime.date(2026, 12, 14)), datetime.datetime(2026, 12, 14))

    def test_minutes_between(self):
        start = datetime.datetime(2026, 12, 14, 7, 30)
        self.assertEqual(timefmt.minutes_between(start, start + datetime.timedelta(hours=2, minutes=15)), 135)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_waitlist.py <<'EOF'
import datetime
import unittest

from booking.errors import Conflict, ValidationError
from booking.repos import appointments, waitlist
from booking.waitlist.join import days_of
from tests.helpers import MONDAY, book, seeded, sent

FRIDAY = MONDAY + datetime.timedelta(days=4)


class JoinTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()

    def join(self, patient="pat_0003", practitioner="prc_05", first=MONDAY, last=FRIDAY, type_code="CONSULT"):
        return self.service.join_waitlist(patient_id=patient, practitioner_id=practitioner, type_code=type_code,
                                          from_day=first, to_day=last)

    def test_join(self):
        entry = self.join()
        self.assertEqual((entry.id, entry.status, entry.from_day, entry.to_day), ("wl_0001", "waiting", "2026-12-14", "2026-12-18"))

    def test_window_must_be_in_order(self):
        with self.assertRaises(ValidationError):
            self.join(first=FRIDAY, last=MONDAY)

    def test_window_at_most_sixty_days(self):
        with self.assertRaises(ValidationError):
            self.join(last=MONDAY + datetime.timedelta(days=61))

    def test_window_must_not_be_over(self):
        with self.assertRaises(ValidationError):
            self.join(first=MONDAY - datetime.timedelta(days=10), last=MONDAY - datetime.timedelta(days=5))

    def test_once_per_practitioner(self):
        self.join()
        with self.assertRaises(Conflict):
            self.join()
        self.assertEqual(self.join(practitioner="prc_01").practitioner_id, "prc_01")

    def test_withdraw(self):
        entry = self.join()
        self.assertEqual(self.service.withdraw(entry.id).status, "withdrawn")
        with self.assertRaises(Conflict):
            self.service.withdraw(entry.id)

    def test_days_of(self):
        self.assertEqual(len(days_of(self.join())), 5)


class SweepTest(unittest.TestCase):
    """Front-desk and app cancellations, swept as cron does every five minutes."""

    def setUp(self):
        self.service = seeded()
        self.service.sweep_waitlist()  # the first run sets the mark
        self.appt = book(self.service, patient="pat_0007", practitioner="prc_05", starts_at="2026-12-15T07:00:00Z")
        self.entry = self.service.join_waitlist(patient_id="pat_0003", practitioner_id="prc_05", type_code="CONSULT",
                                                from_day=MONDAY, to_day=FRIDAY)
        self.service.clock.advance(minutes=2)

    def test_freed_slot_is_offered(self):
        self.service.cancel(self.appt.id, by="front_desk")
        self.service.clock.advance(minutes=3)
        offers = self.service.sweep_waitlist()
        self.assertEqual([o.id for o in offers], [self.entry.id])
        entry = waitlist.get(self.service.conn, self.entry.id)
        self.assertEqual((entry.status, entry.offered_starts_at, entry.offered_appointment_id),
                         ("offered", "2026-12-15T07:00:00Z", self.appt.id))
        self.assertEqual([m.recipient for m in sent(self.service, "waitlist_offer")], ["+254711000403", "wanjiru.k@example.org"])

    def test_app_cancellation_is_offered(self):
        self.service.cancel(self.appt.id, by="patient_app")
        self.service.clock.advance(minutes=3)
        self.assertEqual(len(self.service.sweep_waitlist()), 1)

    def test_each_cancellation_is_swept_once(self):
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.service.sweep_waitlist()
        self.service.clock.advance(minutes=5)
        self.assertEqual(self.service.sweep_waitlist(), [])

    def test_first_come_first_served(self):
        later = self.service.join_waitlist(patient_id="pat_0002", practitioner_id="prc_05", type_code="CONSULT",
                                           from_day=MONDAY, to_day=FRIDAY)
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.service.sweep_waitlist()
        self.assertEqual(waitlist.get(self.service.conn, later.id).status, "waiting")

    def test_window_must_cover_the_day(self):
        waitlist.update(self.service.conn, self.entry.id, status="withdrawn")
        self.service.join_waitlist(patient_id="pat_0002", practitioner_id="prc_05", type_code="CONSULT",
                                   from_day=MONDAY + datetime.timedelta(days=2), to_day=FRIDAY)
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.assertEqual(self.service.sweep_waitlist(), [])

    def test_longer_visit_does_not_fit(self):
        waitlist.update(self.service.conn, self.entry.id, status="withdrawn")
        self.service.join_waitlist(patient_id="pat_0002", practitioner_id="prc_05", type_code="INITIAL",
                                   from_day=MONDAY, to_day=FRIDAY)
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.assertEqual(self.service.sweep_waitlist(), [])

    def test_past_slots_are_not_offered(self):
        self.service.cancel(self.appt.id)
        self.service.clock.set(datetime.datetime(2026, 12, 15, 7, 5))
        self.assertEqual(self.service.sweep_waitlist(), [])

    def test_accept_books_the_slot(self):
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.service.sweep_waitlist()
        entry, appt = self.service.accept_offer(self.entry.id)
        self.assertEqual((entry.status, appt.patient_id, appt.starts_at), ("booked", "pat_0003", "2026-12-15T07:00:00Z"))

    def test_accept_without_offer(self):
        with self.assertRaises(Conflict) as caught:
            self.service.accept_offer(self.entry.id)
        self.assertEqual(caught.exception.code, "no_offer")

    def test_offer_expires(self):
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.service.sweep_waitlist()
        self.service.clock.advance(minutes=121)
        with self.assertRaises(Conflict) as caught:
            self.service.accept_offer(self.entry.id)
        self.assertEqual(caught.exception.code, "offer_expired")
        self.assertEqual(waitlist.get(self.service.conn, self.entry.id).status, "waiting")

    def test_lapsed_offers_go_back_in_the_queue(self):
        self.service.cancel(self.appt.id)
        self.service.clock.advance(minutes=3)
        self.service.sweep_waitlist()
        self.service.clock.advance(minutes=125)
        self.service.sweep_waitlist()
        self.assertEqual(waitlist.get(self.service.conn, self.entry.id).status, "waiting")

    def test_rebooked_slot_is_not_offered(self):
        self.service.cancel(self.appt.id)
        book(self.service, patient="pat_0002", practitioner="prc_05", starts_at="2026-12-15T07:00:00Z")
        self.service.clock.advance(minutes=3)
        self.assertEqual(self.service.sweep_waitlist(), [])
        self.assertEqual(len(appointments.booked_between(self.service.conn, "prc_05", "2026-12-15T00:00:00Z",
                                                         "2026-12-16T00:00:00Z")), 1)


if __name__ == "__main__":
    unittest.main()


class HousekeepingTest(unittest.TestCase):
    def setUp(self):
        self.service = seeded()
        self.entry = self.service.join_waitlist(patient_id="pat_0004", practitioner_id="prc_06", type_code="CONSULT",
                                                from_day=MONDAY, to_day=MONDAY)

    def test_window_still_open(self):
        self.service.clock.set(datetime.datetime(2026, 12, 14, 19, 59))
        self.service.sweep_waitlist()
        self.assertEqual(waitlist.get(self.service.conn, self.entry.id).status, "waiting")

    def test_window_over_in_the_clinics_time(self):
        self.service.clock.set(datetime.datetime(2026, 12, 14, 20, 0))  # midnight in Port Louis
        self.service.sweep_waitlist()
        self.assertEqual(waitlist.get(self.service.conn, self.entry.id).status, "expired")
EOF

printf '__pycache__/\n*.pyc\n*.db\nexports/\nlogs/\n' > .gitignore

# November's production log: about 2 MB, generated from a fixed seed, ignored by git.
python3 - <<'PYEOF'
import datetime
import heapq
import itertools
import os
import random

rng = random.Random(20261130)
START = datetime.datetime(2026, 11, 1)
END = datetime.datetime(2026, 12, 1)
RELEASE = datetime.datetime(2026, 11, 10, 7, 30, 4, 118000)
PATCH = datetime.datetime(2026, 11, 17, 7, 31, 12, 402000)
STAMP = "%Y-%m-%dT%H:%M:%SZ"

CLINICS = {"cln_01": 0, "cln_02": 120, "cln_03": 180, "cln_04": 240}
PREFIX = {"cln_01": "+23324", "cln_02": "+2782", "cln_03": "+25471", "cln_04": "+2305"}
PRACTITIONERS = {"prc_01": ("cln_01", 8, 16), "prc_02": ("cln_01", 8, 13), "prc_03": ("cln_02", 8, 16),
                 "prc_04": ("cln_02", 9, 17), "prc_05": ("cln_03", 8, 16), "prc_06": ("cln_04", 8.5, 15.5)}
TYPES = (("CONSULT", 30, 40), ("INITIAL", 45, 15), ("FOLLOWUP", 15, 20), ("VACCINE", 15, 20), ("YELLOW", 30, 5))
ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
HELP_TEXTS = ("YES", "Thanks", "ok thank you", "STOP", "Can I come at 11 instead?", "cancle", "Who is this?")

lines = []
queue = []
order = itertools.count()
appointments = {}
waitlist = []
patients = {}
state = {"apt": 3811, "wl": 402, "mark": None, "req": 0}
reserved = set()


def schedule(t, fn, *args):
    heapq.heappush(queue, (t, next(order), fn, args))


def emit(t, level, logger, message):
    lines.append(f"{t:%Y-%m-%d %H:%M:%S}.{t.microsecond // 1000:03d} {level} booking.{logger} {message}")


def stamp(t):
    return t.strftime(STAMP)


def reference(n):
    value = (n * 387_420_489 + 104_729) % (32 ** 6)
    chars = []
    for _ in range(6):
        value, digit = divmod(value, 32)
        chars.append(ALPHABET[digit])
    return "BK-" + "".join(reversed(chars))


def req():
    state["req"] += 1
    return f"{rng.getrandbits(32):08x}"


def worker():
    return rng.randint(1, 4)


def ms(low=8, high=90):
    return rng.randint(low, high)


def api(t, method, path, status, low=8, high=90):
    emit(t, "INFO", "api", f"{method} {path} -> {status} [req={req()} worker={worker()} ms={ms(low, high)}]")


def patient(pid, clinic):
    if pid not in patients:
        phone = PREFIX[clinic] + "".join(str(rng.randint(0, 9)) for _ in range(13 - len(PREFIX[clinic])))
        email = "" if rng.random() < 0.12 else f"{pid.replace('pat_', 'p')}@example.org"
        patients[pid] = (phone, email, rng.random() > 0.1)
    return patients[pid]


def queue_messages(t, pid, kind, apt):
    phone, email, sms = patients[pid]
    if sms:
        emit(t, "INFO", "outbox", f"queued sms {kind} to {phone} for {apt}")
    if email:
        emit(t, "INFO", "outbox", f"queued email {kind} to {email} for {apt}")


def overlaps(prc, start, minutes):
    end = start + datetime.timedelta(minutes=minutes)
    for a in appointments.values():
        if a["prc"] == prc and a["status"] == "booked" and a["start"] < end and start < a["start"] + datetime.timedelta(minutes=a["minutes"]):
            return True
    return any(r[0] == prc and r[1] < end and start < r[2] for r in reserved)


def book(t, pid, prc, start, code, minutes, channel="patient_app", slots=True):
    clinic = PRACTITIONERS[prc][0]
    patient(pid, clinic)
    state["apt"] += 1
    apt = f"apt_{state['apt']:04d}"
    ref = reference(state["apt"])
    appointments[apt] = {"prc": prc, "start": start, "minutes": minutes, "status": "booked", "pid": pid, "ref": ref,
                         "clinic": clinic, "created": t, "code": code}
    if slots and channel == "patient_app":
        local_day = (start + datetime.timedelta(minutes=CLINICS[clinic])).date()
        api(t - datetime.timedelta(seconds=rng.randint(20, 300)), "GET",
            f"/practitioners/{prc}/slots?date={local_day}&type={code}", 200, 12, 60)
    emit(t, "INFO", "appointments", f"booked {apt} {ref} for {pid} with {prc} at {stamp(start)} ({code}, {minutes} min, {channel})")
    queue_messages(t, pid, "confirmation", apt)
    if channel == "patient_app":
        api(t, "POST", "/appointments", 201, 20, 120)
    return apt


def cancel(t, apt, by):
    a = appointments[apt]
    if a["status"] != "booked" or a["start"] <= t:
        return
    a["status"] = "cancelled"
    if by == "sms":
        sent = t - datetime.timedelta(seconds=rng.randint(3, 40))
        when = sent.strftime("%Y-%m-%d %H:%M:%S")
    else:
        when = stamp(t)
    a["cancelled_at"], a["by"] = when, by
    emit(t, "INFO", "appointments", f"cancelled {apt} {a['ref']} by {by} at {when}")
    queue_messages(t, a["pid"], "cancellation", apt)
    if by == "sms":
        provider = f"ksm_{rng.getrandbits(40):010x}"
        emit(t, "INFO", "sms", f"sms {provider} from {patients[a['pid']][0]}: 'CANCEL {a['ref']}' -> cancelled")
        api(t, "POST", "/sms/inbound", 200, 15, 70)
    elif by == "patient_app":
        api(t, "POST", f"/appointments/{apt}/cancel", 200, 15, 70)


def junk_sms(t):
    pid = rng.choice(list(patients))
    phone = patients[pid][0]
    provider = f"ksm_{rng.getrandbits(40):010x}"
    emit(t, "INFO", "outbox", f"queued sms help to {phone} for -")
    emit(t, "INFO", "sms", f"sms {provider} from {phone}: {rng.choice(HELP_TEXTS)!r} -> unrecognised")
    api(t, "POST", "/sms/inbound", 200, 10, 40)


def sweep(t):
    since = state["mark"] or stamp(t - datetime.timedelta(hours=1))
    freed = sorted((a["cancelled_at"], apt) for apt, a in appointments.items()
                   if a["status"] == "cancelled" and a["cancelled_at"] > since)
    offers = 0
    for _, apt in freed:
        a = appointments[apt]
        if a["start"] <= t or overlaps(a["prc"], a["start"], a["minutes"]):
            continue
        local_day = (a["start"] + datetime.timedelta(minutes=CLINICS[a["clinic"]])).date()
        for entry in waitlist:
            if entry["prc"] == a["prc"] and entry["status"] == "waiting" and entry["from"] <= local_day <= entry["to"] \
                    and entry["minutes"] <= a["minutes"] and entry["created"] < t:
                entry["status"] = "offered"
                emit(t, "INFO", "waitlist", f"offered {apt}'s slot at {stamp(a['start'])} to {entry['pid']} ({entry['id']})")
                queue_messages(t, entry["pid"], "waitlist_offer", apt)
                offers += 1
                if rng.random() < 0.6:
                    schedule(t + datetime.timedelta(minutes=rng.randint(4, 90), seconds=rng.randint(0, 59)), accept, entry, a)
                break
    state["mark"] = stamp(t)
    emit(t, "INFO", "waitlist", f"waitlist sweep: {len(freed)} new cancellations since {since}, {offers} offers")


def accept(t, entry, freed):
    if overlaps(freed["prc"], freed["start"], freed["minutes"]):
        return
    entry["status"] = "booked"
    apt = book(t, entry["pid"], entry["prc"], freed["start"], freed["code"], freed["minutes"], "waitlist", slots=False)
    emit(t, "INFO", "waitlist", f"{entry['pid']} accepted the offer on {entry['id']}: {appointments[apt]['ref']}")
    api(t, "POST", f"/waitlist/{entry['id']}/accept", 201, 20, 110)


def join(t, pid, prc, first, last, code="CONSULT", minutes=30):
    state["wl"] += 1
    entry = {"id": f"wl_{state['wl']:04d}", "pid": pid, "prc": prc, "from": first, "to": last, "status": "waiting",
             "minutes": minutes, "created": t}
    waitlist.append(entry)
    patient(pid, PRACTITIONERS[prc][0])
    emit(t, "INFO", "waitlist", f"{pid} joined the waitlist for {prc} ({code}, {first}..{last})")
    api(t, "POST", "/waitlist", 201, 15, 60)


def reminders(t):
    start, end = t + datetime.timedelta(hours=24), t + datetime.timedelta(hours=25)
    due = sorted((a["start"], apt) for apt, a in appointments.items()
                 if a["status"] == "booked" and start <= a["start"] < end and a["created"] < t)
    for _, apt in due:
        queue_messages(t, appointments[apt]["pid"], "reminder", apt)
    emit(t, "INFO", "reminders", f"reminder run {stamp(t)}: window {stamp(start)}..{stamp(end)}, {len(due)} sent")


def attendance(t, apt):
    a = appointments[apt]
    if a["status"] != "booked":
        return
    a["status"] = "completed" if rng.random() > 0.07 else "no_show"
    emit(t, "INFO", "appointments", f"{apt} {a['ref']} marked {a['status']}")


def random_start(prc, day):
    clinic, opens, closes = PRACTITIONERS[prc]
    code, minutes, _ = rng.choices(TYPES, weights=[w for _, _, w in TYPES])[0]
    slots = int((closes - opens) * 4) - minutes // 15
    local = datetime.datetime.combine(day, datetime.time()) + datetime.timedelta(hours=opens, minutes=15 * rng.randint(0, slots))
    return local - datetime.timedelta(minutes=CLINICS[clinic]), code, minutes


def random_booking(t):
    prc = rng.choice(list(PRACTITIONERS))
    day = (t + datetime.timedelta(days=rng.choice([1, 1, 2, 2, 3, 4, 5, 7, 9, 12]))).date()
    if day.weekday() >= 5:
        return
    start, code, minutes = random_start(prc, day)
    if start <= t + datetime.timedelta(hours=26) or overlaps(prc, start, minutes):
        return
    pid = f"pat_{rng.randint(1, 980):04d}"
    apt = book(t, pid, prc, start, code, minutes, rng.choice(["patient_app"] * 4 + ["front_desk"]))
    roll = rng.random()
    if roll < 0.16:
        when = t + (start - t) * rng.uniform(0.2, 0.95)
        if START <= when < END:
            by = rng.choice(["patient_app", "patient_app", "front_desk"] + (["sms", "sms", "sms"] if when >= RELEASE else []))
            schedule(when, cancel, apt, by)
    elif start < END:
        schedule(start + datetime.timedelta(minutes=minutes + rng.randint(3, 40), seconds=rng.randint(0, 59)), attendance, apt)


def note(t, level, logger, message):
    emit(t, level, logger, message)


def noise(t):
    kind = rng.random()
    pid = f"pat_{rng.randint(1, 980):04d}"
    if kind < 0.35:
        api(t, "GET", f"/patients/{pid}/appointments", 200, 6, 40)
    elif kind < 0.55:
        api(t, "GET", f"/appointments/{rng.choice(list(appointments) or ['apt_3800'])}", 200, 5, 30)
    elif kind < 0.7:
        api(t, "GET", "/clinics", 200, 2, 9)
    elif kind < 0.85:
        prc = rng.choice(list(PRACTITIONERS))
        day = (t + datetime.timedelta(days=rng.randint(1, 10))).date()
        api(t, "GET", f"/practitioners/{prc}/slots?date={day}&type={rng.choice(TYPES)[0]}", 200, 12, 60)
    elif kind < 0.95:
        api(t, "GET", f"/appointments/BK-{''.join(rng.choice(ALPHABET) for _ in range(6))}", 404, 3, 12)
    else:
        emit(t, "WARN", "db", f"slow query {rng.randint(500, 1900)}ms: SELECT * FROM appointments WHERE patient_id = '{pid}'")


def office(day, clinic, first=7, last=19):
    offset = CLINICS[clinic]
    local = datetime.datetime.combine(day, datetime.time()) + datetime.timedelta(seconds=rng.randint(first * 3600, last * 3600),
                                                                               milliseconds=rng.randint(0, 999))
    return local - datetime.timedelta(minutes=offset)


def at(month, day, hour, minute, second=0, millis=0):
    return datetime.datetime(2026, month, day, hour, minute, second, millis * 1000)


# Planted cases.
R1A = (at(11, 17, 9, 0), 45, "prc_01")
R1B = (at(11, 19, 8, 0), 45, "prc_03")
R2 = (at(11, 24, 7, 0), 30, "prc_05")
R3 = (at(11, 19, 9, 0), 30, "prc_01")
for start, minutes, prc in (R1A, R1B, R2, R3):
    reserved.add((prc, start - datetime.timedelta(minutes=45), start + datetime.timedelta(minutes=minutes + 45)))
planted = {}


def plant(t, key, pid, prc, start, code, minutes, channel="patient_app"):
    reserved.discard(next((r for r in reserved if r[0] == prc and r[1] <= start < r[2]), None))
    planted[key] = book(t, pid, prc, start, code, minutes, channel)
    reserved.add((prc, start - datetime.timedelta(minutes=45), start + datetime.timedelta(minutes=minutes + 45)))
    reserved_key[key] = start


reserved_key = {}


def plant_overlap(t, key, pid, prc, start, code, minutes):
    planted[key] = book(t, pid, prc, start, code, minutes)


def plant_cancel_sms(t, key):
    cancel(t, planted[key], "sms")


def plant_attend(t, key, outcome):
    a = appointments[planted[key]]
    a["status"] = outcome
    emit(t, "INFO", "appointments", f"{planted[key]} {a['ref']} marked {outcome}")


day = START.date()
while day < END.date():
    midnight = datetime.datetime.combine(day, datetime.time())
    for hour in range(24):
        schedule(midnight + datetime.timedelta(hours=hour, milliseconds=rng.randint(40, 400)), reminders)
    for minute in range(0, 24 * 60, 5):
        schedule(midnight + datetime.timedelta(minutes=minute, milliseconds=rng.randint(500, 1900)), sweep)
    if day.weekday() < 6:
        for clinic in CLINICS:
            for _ in range(rng.randint(14, 22)):
                schedule(office(day, clinic), random_booking)
            for _ in range(rng.randint(1, 3)):
                prc = rng.choice([p for p, v in PRACTITIONERS.items() if v[0] == clinic])
                first = day + datetime.timedelta(days=rng.randint(1, 4))
                schedule(office(day, clinic), join, f"pat_{rng.randint(1, 980):04d}", prc, first,
                         first + datetime.timedelta(days=rng.randint(2, 8)))
    for _ in range(rng.randint(60, 110)):
        schedule(office(day, rng.choice(list(CLINICS)), 6, 22), noise)
    if midnight >= RELEASE - datetime.timedelta(hours=8):
        for _ in range(rng.randint(2, 6)):
            schedule(office(day, rng.choice(list(CLINICS)), 8, 21), lambda t: junk_sms(t) if t >= RELEASE else None)
    day += datetime.timedelta(days=1)

schedule(RELEASE, note, "INFO", "", "starting booking 2.6.0 (workers=4, db=/srv/booking/booking.db)")
schedule(RELEASE + datetime.timedelta(milliseconds=210), note, "INFO", "migrations", "applied migration 0004_sms_replies")
schedule(PATCH, note, "INFO", "", "starting booking 2.6.1 (workers=4, db=/srv/booking/booking.db)")
schedule(PATCH + datetime.timedelta(milliseconds=95), note, "INFO", "migrations", "no pending migrations")

# Report 1: an initial assessment, then a shorter visit booked inside it.
schedule(at(11, 12, 14, 22, 9, 311), plant, "r1a", "pat_0984", "prc_01", R1A[0], "INITIAL", 45)
schedule(at(11, 16, 19, 5, 44, 87), plant_overlap, "r1a2", "pat_0985", "prc_01", at(11, 17, 9, 30), "FOLLOWUP", 15)
schedule(at(11, 17, 10, 2, 13, 540), plant_attend, "r1a", "completed")
schedule(at(11, 17, 10, 14, 51, 9), plant_attend, "r1a2", "completed")
schedule(at(11, 15, 9, 41, 30, 702), plant, "r1b", "pat_0986", "prc_03", R1B[0], "INITIAL", 45)
schedule(at(11, 18, 12, 18, 2, 455), plant_overlap, "r1b2", "pat_0987", "prc_03", at(11, 19, 8, 15), "CONSULT", 30)
schedule(at(11, 19, 8, 52, 40, 118), plant_attend, "r1b", "completed")
schedule(at(11, 19, 9, 1, 7, 320), plant_attend, "r1b2", "completed")
# Report 2: Dr Achieng's 10:00 (07:00 UTC) on 24 Nov, cancelled by SMS the evening before, three patients waiting.
schedule(at(11, 16, 11, 3, 17, 640), plant, "r2", "pat_0988", "prc_05", R2[0], "CONSULT", 30)
schedule(at(11, 19, 8, 12, 5, 13), join, "pat_0655", "prc_05", datetime.date(2026, 11, 23), datetime.date(2026, 11, 27))
schedule(at(11, 20, 13, 44, 58, 902), join, "pat_0671", "prc_05", datetime.date(2026, 11, 24), datetime.date(2026, 11, 26))
schedule(at(11, 21, 6, 30, 21, 77), join, "pat_0249", "prc_05", datetime.date(2026, 11, 23), datetime.date(2026, 11, 30))
schedule(at(11, 23, 18, 41, 19, 506), plant_cancel_sms, "r2")
# Report 3: booked at 15:10 for 09:00 the next morning; the reminder run for that hour had already gone.
schedule(at(11, 18, 15, 10, 33, 218), plant, "r3", "pat_0989", "prc_01", R3[0], "CONSULT", 30)
schedule(at(11, 19, 9, 41, 2, 660), plant_attend, "r3", "no_show")

while queue:
    t, _, fn, args = heapq.heappop(queue)
    if t >= END:
        continue
    fn(t, *args)

for i, line in enumerate(lines):
    lines[i] = line.replace("booking. ", "booking ")
os.makedirs("logs", exist_ok=True)
with open("logs/booking-2026-11.log", "w") as out:
    out.write("\n".join(lines) + "\n")
PYEOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "booking service"
