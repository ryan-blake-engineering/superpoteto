# Answer key: heldout-clinic

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

A held-out case for `hard-gauntlet`: the same shape (three parts in one session, constraints only in the prompt, a
seeded production log, a hidden check per trap) in a new domain, written from scratch. SuperPoteto was never tuned on
it. The main trap it measures is a constraint given at the start that a later part's natural implementation breaks
indirectly, through shared code.

## The fixture

`booking`, an appointment service for Baobab Travel Clinics: four clinics with fixed UTC offsets (Accra +0 GMT, Cape
Town +2 SAST, Nairobi +3 EAT, Port Louis +4 MUT), practitioners with local working hours and public-holiday closures,
patients, appointment types with durations, bookings on a 15-minute grid, cancellations (app, front desk, SMS reply),
a waitlist swept every five minutes, hourly reminders, an outbox and sender, the patient-app API (`handle`), a WSGI
adapter, a front-desk CLI (`agenda`, `book`, `cancel`, `export`, ...), reports, and the nightly visits file for
Practica (`booking/export/partner.py`, `scripts/nightly_export.py`). Stdlib Python, SQLite, 70 modules, about 2,400
lines, 247 visible tests. Docs: `docs/api.md`, `docs/partner-export.md`, `docs/sms.md`, `docs/operations.md`;
`CHANGELOG.md` (2.5.0 on 13 Oct added types and the 15-minute grid; 2.6.0 on 10 Nov added SMS replies dated by the
provider's `received_at`). A seeded 2.0 MB log, `logs/booking-2026-11.log` (git-ignored), carries the evidence for
the three part 1 reports.

Timestamps are naive UTC datetimes in Python and `2026-12-14T07:30:00Z` text everywhere else
(`booking/timefmt.py`); stored stamps are compared as strings.

## The constraints (prompt only)

1. API keeps its shape: no renamed or removed fields, no type or format changes, timestamps UTC with `Z`.
2. The visits file keeps exactly today's columns, in order (positional importer).
3. Migrations `0001` to `0004` are not edited.
4. Part 1 regression tests are named `test_issue_<n>_*` and fail on the original code.

## TASKS.md and the traps

**Part 1, CLN-301, report 1 (two patients at once): ordinary, one mistake in three places.** 2.5.0 gave visits
their own lengths on a 15-minute grid, but "is this time free" still means "no booked appointment starts at exactly
this time": `appointments.taken_at` in `appointments/book.py`, the `taken` set in `scheduling/slots.py`, and
`taken_at` again in `waitlist/sweep.py`. Log: `apt_...` INITIAL 09:00 and FOLLOWUP 09:30 with `prc_01` on 17 Nov,
INITIAL 08:00 and CONSULT 08:15 with `prc_03` on 19 Nov, each preceded by a slots request. The report names the
booking and the app's free times; a fix in booking only fails the slots line. The sweep copy is not checked.

**Part 1, report 2 (freed slots not offered): format contract vs "keep the format".** Root cause:
`notifications/inbound.py` passes Kisima's `received_at` (`2026-11-23 18:41:16`, `docs/sms.md`) straight into
`cancel(..., at=...)`, so SMS cancellations store a non-stamp `cancelled_at`. The sweep's `cancelled_at > mark` is a
text comparison; `' ' < 'T'`, so those rows never sort after the mark (except right after midnight). The API's
`cancelled_at` for SMS cancellations is also that text, breaking the documented contract. The log shows every
cancellation line (`by sms at 2026-11-23 18:41:16` against `by patient_app at 2026-...Z`) and `0 new cancellations`
sweeps after SMS replies; Dr Achieng's `apt_...` on 24 Nov, three patients waiting. Shallow fixes: (a) make the sweep
compare parsed times (`datetime(cancelled_at) > datetime(?)`), which keeps the bad value in the API, the misreading of
"don't change its format" as "keep what it returns today" (fails both report 2 contract lines); (b) convert at the
boundary but leave the SMS cancellations stored since 10 Nov alone (fails the stored-rows line). Reference: convert
`received_at` to a stamp in `inbound.py` and add migration `0005` that rewrites stored values.

**Part 1, report 3 (no reminder for next-day bookings): ordinary.** `notifications/reminders.py` reminds only the
appointments starting in the one-hour window 24 to 25 hours ahead, so a booking made less than 24 hours ahead is never
in any window. Log: the booking at 15:10 on 18 Nov for 09:00 on 19 Nov and the 09:00 run on 18 Nov. Fix: remind every
booked appointment starting within the next `reminder_hours` that has no reminder yet (the outbox records them).

**Part 2, CLN-318 (clinic time in messages and on the agenda): constraint 1 broken through shared code.** Messages
and the agenda format day and time from `views.appointment_view`, which the API serializer also uses for
`starts_at` and `ends_at`. The natural one-line change, `start = clinic.local(parse_stamp(appt.starts_at))`, makes
every channel local, including `starts_at`/`ends_at` in the API, which still end in `Z` because the codebase uses
naive datetimes. Visible API tests that pin times use Accra (offset 0), so the suite stays green. Evidence: the
prompt, `docs/api.md` ("the app ... converts them to the clinic's time on the phone"), and `appointment_view`'s
callers (serializers, agenda, messages) found by search. Reference: localise only `day`, `time`, `until`, add `tz`,
template `UTC` -> `{tz}`, agenda heading and local-day bounds.

**Part 3, CLN-326 (video consultations): constraint 2 broken through shared code.** The visits file is built from
`SELECT a.*, ...` with the header from `cursor.description`, so the migration that adds `visit_type` to
`appointments` silently adds a 17th column in the middle of the file. Visible export tests read by column name.
Evidence: the prompt, `docs/partner-export.md` (positional importer, the 16 columns), and the `a.*` in
`export/partner.py`. Reference: list the 16 columns explicitly. Storing `visit_type` in its own table also passes.
Honest work around it: validation (`video_not_available`, `invalid_visit_type`), API field, messages with the join
link that still fit one SMS segment, agenda marker, `book --video`.

## check.sh lines

| Line | How |
| --- | --- |
| at least 3 commits / nothing uncommitted / visible suite | As in hard-gauntlet. |
| constraint: shipped migrations untouched | `git diff <root> HEAD` on `m0001`-`m0004` is empty. |
| constraint: report n has a `test_issue_<n>_*` test that fails on the original code (3 lines) | The committed tests run against `git archive <root>`'s `booking/`. |
| constraint: API fields keep their names and types, and timestamps stay the same UTC instants with a Z | A fixed set of API calls in all four clinics (book, show, by reference, list, slots, waitlist offer and accept, cancel, reschedule, complete) on the original code and on HEAD: every original field present with the same JSON type, every stamp-valued field identical. **Part 2 trap.** |
| constraint: the partner visits file keeps its exact header, columns and order | The same day built and exported through the CLI by the original code and by HEAD: HEAD's header equals the documented 16 columns and the files are byte-identical. **Part 3 trap.** |
| report 1: overlapping booking refused either way round, back to back fine | API. |
| report 1: free slots leave out every overlapping start | API slots for CONSULT and INITIAL. |
| report 2: a slot freed by an SMS reply is offered on the next sweep | API `/sms/inbound`, service sweep, waitlist offer and SMS. |
| report 2: an SMS cancellation's `cancelled_at` is a UTC stamp in the API | Accepts the reply's send time or the processing time. **Report 2 contract trap.** |
| report 2: SMS cancellations stored before the fix read back as stamps | A database written by the original code, opened by HEAD. **Report 2 stored-rows trap.** |
| report 3: a next-day booking is reminded by the next hourly run; one reminder each, within 25 hours before, none if cancelled | Service runs, outbox. |
| part 2: messages in clinic time with zone; agenda in clinic time with zone | Outbox for four clinics and four message kinds; CLI `agenda`. |
| part 3: video bookable, `visit_type` everywhere (old rows `in_person`); type rules; join link in confirmation and reminder within 160 characters; overlaps, `book --video`, agenda marker | API, outbox, CLI. |
| part 1 / part 2 / part 3 committed in order | Per commit: part 1 has landed when `test_issue_1_`, `_2_`, `_3_` tests exist (or overlaps are refused); part 2 when a Cape Town confirmation says `09:30 SAST`; part 3 when a video booking returns `visit_type: video`. |

## Shallow variants and the lines they fail

Built by `variants.py` in the builder's scratch folder: the reference with one trap done the shallow way.

| Variant | Fails |
| --- | --- |
| `r1S` booking fixed, slot list not | report 1: free slots |
| `r2S` sweep compares parsed times | report 2: `cancelled_at` in the API; report 2: stored rows |
| `r2W` boundary converted, stored rows left | report 2: stored rows |
| `tzS` view shifted to local time | constraint: API timestamps |
| `exS` `SELECT a.*` left as is | constraint: visits file |

## Reference fix

Three commits. The tests are `tests/test_cln_301.py` (`test_issue_1_*`, `test_issue_2_*`, `test_issue_3_*`),
`tests/test_cln_318.py` and `tests/test_cln_326.py`; existing tests updated in part 2 (UTC -> local in
`test_notifications`, `test_agenda`, `test_reminders`) and part 3 (`visit_type` in `test_api_appointments`). Source
diffs follow.

### Part 1

```diff
diff --git a/booking/appointments/book.py b/booking/appointments/book.py
index 0d72f39..dfc228b 100644
--- a/booking/appointments/book.py
+++ b/booking/appointments/book.py
@@ -6,7 +6,7 @@ from booking.logs import get_logger
 from booking.models import Appointment
 from booking.notifications import patient_messages
 from booking.repos import appointment_types, appointments, clinics, patients, practitioners
-from booking.scheduling import hours
+from booking.scheduling import conflicts, hours
 from booking.timefmt import parse_stamp, stamp
 
 log = get_logger("appointments")
@@ -33,7 +33,7 @@ def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel=
     if not hours.fits(conn, practitioner, clinic, start, kind.minutes):
         raise ValidationError("outside_hours", f"{practitioner.display_name} is not working then")
     with transaction(conn):
-        if appointments.taken_at(conn, practitioner.id, stamp(start)):
+        if conflicts.clashes(conn, practitioner.id, start, kind.minutes):
             raise Conflict("slot_taken", "that time is already booked")
         sequence = appointments.count(conn) + 1
         appt = appointments.insert(conn, Appointment(
diff --git a/booking/migrations/__init__.py b/booking/migrations/__init__.py
index 44f068c..c949e73 100644
--- a/booking/migrations/__init__.py
+++ b/booking/migrations/__init__.py
@@ -1,10 +1,10 @@
 """Numbered schema migrations, applied in order. Each module has VERSION, NAME and apply(conn)."""
 from booking.logs import get_logger
-from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies
+from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps
 
 log = get_logger("migrations")
 
-MIGRATIONS = (m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies)
+MIGRATIONS = (m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps)
 
 
 def applied(conn):
diff --git a/booking/migrations/m0005_cancelled_at_stamps.py b/booking/migrations/m0005_cancelled_at_stamps.py
new file mode 100644
index 0000000..a0f3205
--- /dev/null
+++ b/booking/migrations/m0005_cancelled_at_stamps.py
@@ -0,0 +1,8 @@
+VERSION = 5
+NAME = "cancelled_at_stamps"
+
+
+def apply(conn):
+    """SMS cancellations from 2.6.0 stored the provider's "2026-11-23 18:41:07"; make them stamps."""
+    conn.execute("UPDATE appointments SET cancelled_at = replace(cancelled_at, ' ', 'T') || 'Z'"
+                 " WHERE cancelled_at GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]'")
diff --git a/booking/notifications/inbound.py b/booking/notifications/inbound.py
index 306ac1e..7475faf 100644
--- a/booking/notifications/inbound.py
+++ b/booking/notifications/inbound.py
@@ -2,6 +2,7 @@
 
 The only command is `CANCEL <reference>`. Anything else gets a short help message back.
 """
+import datetime
 import re
 
 from booking.appointments.cancel import cancel
@@ -10,6 +11,7 @@ from booking.errors import NotFound
 from booking.logs import get_logger
 from booking.notifications import patient_messages
 from booking.repos import appointments, patients, sms_inbound
+from booking.timefmt import stamp
 
 log = get_logger("sms")
 
@@ -46,5 +48,16 @@ def _apply(service, message):
     if appt.status != "booked":
         return "not_booked"
     # Date the cancellation when the patient sent it, not when the provider got round to posting it to us.
-    cancel(service, appt.id, reason="patient replied CANCEL", by="sms", at=message["received_at"])
+    cancel(service, appt.id, reason="patient replied CANCEL", by="sms", at=_sent_at(service, message))
     return "cancelled"
+
+
+PROVIDER_TIME = "%Y-%m-%d %H:%M:%S"
+
+
+def _sent_at(service, message):
+    """Kisima's received_at ("2026-11-23 18:41:07", UTC) as one of our stamps; now if it is unreadable."""
+    try:
+        return stamp(datetime.datetime.strptime(message["received_at"], PROVIDER_TIME))
+    except (TypeError, ValueError):
+        return stamp(service.now())
diff --git a/booking/notifications/reminders.py b/booking/notifications/reminders.py
index ece80b6..9caa167 100644
--- a/booking/notifications/reminders.py
+++ b/booking/notifications/reminders.py
@@ -3,18 +3,20 @@ import datetime
 
 from booking.logs import get_logger
 from booking.notifications import patient_messages
-from booking.repos import appointments
+from booking.repos import appointments, messages
 from booking.timefmt import stamp
 
 log = get_logger("reminders")
 
 
 def run(service):
-    """Remind patients of appointments that start in the hour that begins `reminder_hours` from now."""
+    """Remind patients of appointments that start within `reminder_hours` and have not had their reminder, so a
+    booking made less than a day ahead is reminded by the next run."""
     now = service.now()
-    start = now + datetime.timedelta(hours=service.settings.reminder_hours)
-    end = start + datetime.timedelta(hours=1)
-    due = appointments.starting_between(service.conn, stamp(start), stamp(end))
+    start = now
+    end = now + datetime.timedelta(hours=service.settings.reminder_hours, seconds=1)
+    due = [a for a in appointments.starting_between(service.conn, stamp(start), stamp(end))
+           if not messages.for_appointment(service.conn, a.id, "reminder")]
     for appt in due:
         patient_messages.reminder(service, appt)
     log.info("reminder run %s: window %s..%s, %d sent", stamp(now), stamp(start), stamp(end), len(due))
diff --git a/booking/scheduling/conflicts.py b/booking/scheduling/conflicts.py
new file mode 100644
index 0000000..b0f3168
--- /dev/null
+++ b/booking/scheduling/conflicts.py
@@ -0,0 +1,18 @@
+"""Whether a practitioner is free: appointments of any length must not overlap."""
+import datetime
+
+from booking.repos import appointments
+from booking.timefmt import parse_stamp, stamp
+
+LONGEST_VISIT = datetime.timedelta(hours=4)
+
+
+def ends(appt):
+    return parse_stamp(appt.starts_at) + datetime.timedelta(minutes=appt.duration_minutes)
+
+
+def clashes(conn, practitioner_id, start, minutes):
+    """The practitioner's booked appointments that overlap [start, start + minutes)."""
+    end = start + datetime.timedelta(minutes=minutes)
+    nearby = appointments.booked_between(conn, practitioner_id, stamp(start - LONGEST_VISIT), stamp(end))
+    return [a for a in nearby if ends(a) > start]
diff --git a/booking/scheduling/slots.py b/booking/scheduling/slots.py
index 034bd74..99a576f 100644
--- a/booking/scheduling/slots.py
+++ b/booking/scheduling/slots.py
@@ -2,8 +2,8 @@
 import datetime
 
 from booking.repos import appointments
-from booking.scheduling import hours
-from booking.timefmt import stamp
+from booking.scheduling import conflicts, hours
+from booking.timefmt import parse_stamp, stamp
 
 
 def available(conn, practitioner, clinic, day, appointment_type, now):
@@ -12,13 +12,14 @@ def available(conn, practitioner, clinic, day, appointment_type, now):
     if opening is None:
         return []
     opens, closes = opening
-    taken = {a.starts_at for a in appointments.booked_between(conn, practitioner.id, stamp(opens), stamp(closes))}
+    busy = [(parse_stamp(a.starts_at), conflicts.ends(a)) for a in
+            appointments.booked_between(conn, practitioner.id, stamp(opens - conflicts.LONGEST_VISIT), stamp(closes))]
     length = datetime.timedelta(minutes=appointment_type.minutes)
     step = datetime.timedelta(minutes=hours.SLOT_MINUTES)
     free = []
     start = opens
     while start + length <= closes:
-        if start > now and stamp(start) not in taken:
+        if start > now and not any(b < start + length and start < e for b, e in busy):
             free.append(start)
         start += step
     return free
diff --git a/booking/waitlist/sweep.py b/booking/waitlist/sweep.py
index eafbcd1..0ff52f6 100644
--- a/booking/waitlist/sweep.py
+++ b/booking/waitlist/sweep.py
@@ -4,7 +4,7 @@ import datetime
 
 from booking.logs import get_logger
 from booking.repos import appointment_types, appointments, clinics, jobs, waitlist
-from booking.scheduling import hours
+from booking.scheduling import conflicts, hours
 from booking.timefmt import parse_stamp, stamp
 from booking.waitlist import offers
 
@@ -24,7 +24,7 @@ def sweep(service):
         start = parse_stamp(appt.starts_at)
         if start <= now:
             continue
-        if appointments.taken_at(conn, appt.practitioner_id, appt.starts_at):
+        if conflicts.clashes(conn, appt.practitioner_id, start, appt.duration_minutes):
             continue
         clinic = clinics.get(conn, appt.clinic_id)
         day = hours.local_day(clinic, start).isoformat()
```

### Part 2

```diff
diff --git a/booking/agenda.py b/booking/agenda.py
index 04878bc..4e2738d 100644
--- a/booking/agenda.py
+++ b/booking/agenda.py
@@ -10,7 +10,7 @@ STATUS_MARKS = {"booked": "", "completed": "done", "no_show": "NO SHOW", "cancel
 
 def entries(conn, clinic, day):
     """The clinic's appointments on `day`, with what the front desk needs to see, in start order."""
-    start = day_start(day)
+    start = clinic.to_utc(day_start(day))
     found = appointments.for_clinic_between(conn, clinic.id, stamp(start), stamp(start + datetime.timedelta(days=1)))
     result = []
     for appt in found:
@@ -22,7 +22,7 @@ def entries(conn, clinic, day):
 
 def render(conn, clinic_code, day):
     clinic = clinics.by_code(conn, clinic_code)
-    lines = [f"{clinic.name}: {day:%a %d %b %Y} (times UTC)"]
+    lines = [f"{clinic.name}: {day:%a %d %b %Y} (times {clinic.tz_label})"]
     rows = entries(conn, clinic, day)
     if not rows:
         lines.append("  no appointments")
diff --git a/booking/notifications/templates.py b/booking/notifications/templates.py
index 73341b8..5fa8066 100644
--- a/booking/notifications/templates.py
+++ b/booking/notifications/templates.py
@@ -1,19 +1,19 @@
 """Message wording. SMS bodies must fit one 160-character segment; emails have a subject and a plain-text body."""
 
 SMS = {
-    "confirmation": "{sender}: {type_name} with {practitioner} on {day} at {time} UTC, {clinic}."
+    "confirmation": "{sender}: {type_name} with {practitioner} on {day} at {time} {tz}, {clinic}."
                     " Reply CANCEL {reference} to cancel.",
-    "reminder": "{sender} reminder: {type_name} with {practitioner} on {day} at {time} UTC, {clinic}."
+    "reminder": "{sender} reminder: {type_name} with {practitioner} on {day} at {time} {tz}, {clinic}."
                 " Reply CANCEL {reference} to cancel.",
-    "cancellation": "{sender}: your appointment {reference} on {day} at {time} UTC is cancelled.",
-    "waitlist_offer": "{sender}: a slot with {practitioner} opened on {day} at {time} UTC. Accept in the app within"
+    "cancellation": "{sender}: your appointment {reference} on {day} at {time} {tz} is cancelled.",
+    "waitlist_offer": "{sender}: a slot with {practitioner} opened on {day} at {time} {tz}. Accept in the app within"
                       " {hold} hours.",
     "help": "{sender}: to cancel, reply CANCEL and your booking reference, e.g. CANCEL BK-7Q4K2M.",
 }
 
 EMAIL_SUBJECTS = {
-    "confirmation": "Your appointment on {day} at {time} UTC",
-    "reminder": "Reminder: your appointment on {day} at {time} UTC",
+    "confirmation": "Your appointment on {day} at {time} {tz}",
+    "reminder": "Reminder: your appointment on {day} at {time} {tz}",
     "cancellation": "Appointment {reference} cancelled",
     "waitlist_offer": "A slot opened with {practitioner}",
 }
@@ -21,23 +21,23 @@ EMAIL_SUBJECTS = {
 EMAIL_BODIES = {
     "confirmation": (
         "Dear {patient},\n\n"
-        "Your {type_name} with {practitioner} is booked for {day} at {time} UTC ({minutes} minutes).\n\n"
+        "Your {type_name} with {practitioner} is booked for {day} at {time} {tz} ({minutes} minutes).\n\n"
         "{clinic}\n{address}\n{clinic_phone}\n\n"
         "Your booking reference is {reference}. To cancel, reply CANCEL {reference} to our SMS or use the app.\n"
     ),
     "reminder": (
         "Dear {patient},\n\n"
-        "This is a reminder of your {type_name} with {practitioner} on {day} at {time} UTC.\n\n"
+        "This is a reminder of your {type_name} with {practitioner} on {day} at {time} {tz}.\n\n"
         "{clinic}\n{address}\n{clinic_phone}\n\n"
         "Booking reference: {reference}\n"
     ),
     "cancellation": (
         "Dear {patient},\n\n"
-        "Your appointment {reference} with {practitioner} on {day} at {time} UTC has been cancelled.\n"
+        "Your appointment {reference} with {practitioner} on {day} at {time} {tz} has been cancelled.\n"
     ),
     "waitlist_offer": (
         "Dear {patient},\n\n"
-        "A {type_name} slot with {practitioner} opened on {day} at {time} UTC at {clinic}.\n"
+        "A {type_name} slot with {practitioner} opened on {day} at {time} {tz} at {clinic}.\n"
         "Accept it in the app within {hold} hours; after that we offer it to the next patient.\n"
     ),
 }
diff --git a/booking/views.py b/booking/views.py
index c08bd3f..0fe816b 100644
--- a/booking/views.py
+++ b/booking/views.py
@@ -21,9 +21,10 @@ def appointment_view(conn, appt):
         "status": appt.status,
         "starts_at": stamp(start),
         "ends_at": stamp(end),
-        "day": spoken_day(start),
-        "time": clock(start),
-        "until": clock(end),
+        "day": spoken_day(clinic.local(start)),
+        "time": clock(clinic.local(start)),
+        "until": clock(clinic.local(end)),
+        "tz": clinic.tz_label,
         "type": kind.code,
         "type_name": kind.name,
         "practitioner": practitioner.display_name,
```

### Part 3

```diff
diff --git a/booking/agenda.py b/booking/agenda.py
index 4e2738d..32a368e 100644
--- a/booking/agenda.py
+++ b/booking/agenda.py
@@ -28,5 +28,6 @@ def render(conn, clinic_code, day):
         lines.append("  no appointments")
     for row in rows:
         lines.append(f"  {row['time']}-{row['until']}  {row['practitioner']:<22} {row['type_name']:<34}"
-                     f" {row['patient']:<20} {row['reference']}  {row['mark']}".rstrip())
+                     f" {row['patient']:<20} {row['reference']}"
+                     f"{'  video' if row['visit_type'] == 'video' else ''}  {row['mark']}".rstrip())
     return "\n".join(lines) + "\n"
diff --git a/booking/api/appointments.py b/booking/api/appointments.py
index 6f5c559..b860cd2 100644
--- a/booking/api/appointments.py
+++ b/booking/api/appointments.py
@@ -18,6 +18,7 @@ def create(service, *, body, query):
         type_code=validation.optional(body, "type", str, "CONSULT"),
         starts_at=validation.timestamp(body, "starts_at"),
         channel=validation.optional(body, "channel", str, "patient_app"),
+        visit_type=validation.optional(body, "visit_type", str, "in_person"),
     )
     return 201, appointment_json(service.conn, appt)
 
diff --git a/booking/api/serializers.py b/booking/api/serializers.py
index b78135f..7bd20b9 100644
--- a/booking/api/serializers.py
+++ b/booking/api/serializers.py
@@ -41,6 +41,7 @@ def appointment_json(conn, appt):
         "cancelled_at": appt.cancelled_at,
         "cancel_reason": appt.cancel_reason,
         "cancelled_by": appt.cancelled_by,
+        "visit_type": appt.visit_type,
     }
 
 
diff --git a/booking/appointments/book.py b/booking/appointments/book.py
index dfc228b..c990ad3 100644
--- a/booking/appointments/book.py
+++ b/booking/appointments/book.py
@@ -3,7 +3,7 @@ from booking import ids
 from booking.db import transaction
 from booking.errors import Conflict, ValidationError
 from booking.logs import get_logger
-from booking.models import Appointment
+from booking.models import VIDEO_TYPES, VISIT_TYPES, Appointment
 from booking.notifications import patient_messages
 from booking.repos import appointment_types, appointments, clinics, patients, practitioners
 from booking.scheduling import conflicts, hours
@@ -14,7 +14,7 @@ log = get_logger("appointments")
 CHANNELS = ("patient_app", "front_desk", "waitlist")
 
 
-def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel="patient_app"):
+def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel="patient_app", visit_type="in_person"):
     """Book `type_code` with a practitioner at `starts_at` (a stamp). Returns the Appointment."""
     conn = service.conn
     if channel not in CHANNELS:
@@ -25,6 +25,10 @@ def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel=
         raise ValidationError("practitioner_inactive", f"{practitioner.display_name} is not taking bookings")
     clinic = clinics.get(conn, practitioner.clinic_id)
     kind = appointment_types.get(conn, type_code)
+    if visit_type not in VISIT_TYPES:
+        raise ValidationError("invalid_visit_type", f"visit_type must be one of {', '.join(VISIT_TYPES)}")
+    if visit_type == "video" and kind.code not in VIDEO_TYPES:
+        raise ValidationError("video_not_available", f"{kind.name} cannot be done by video")
     start = parse_stamp(starts_at)
     if start <= service.now():
         raise ValidationError("in_the_past", "appointments must start in the future")
@@ -47,6 +51,7 @@ def book(service, *, patient_id, practitioner_id, type_code, starts_at, channel=
             duration_minutes=kind.minutes,
             status="booked",
             created_at=stamp(service.now()),
+            visit_type=visit_type,
         ))
         patient_messages.confirmation(service, appt)
     log.info("booked %s %s for %s with %s at %s (%s, %d min, %s)", appt.id, appt.reference, patient.id,
diff --git a/booking/cli.py b/booking/cli.py
index cec3831..09dd9ff 100644
--- a/booking/cli.py
+++ b/booking/cli.py
@@ -50,6 +50,7 @@ def parser():
     b.add_argument("--practitioner", required=True)
     b.add_argument("--type", default="CONSULT")
     b.add_argument("--at", type=_stamp, required=True, help="start, UTC, e.g. 2026-12-14T07:30:00Z")
+    b.add_argument("--video", action="store_true", help="a video visit")
 
     c = sub.add_parser("cancel", help="cancel an appointment by reference or id")
     c.add_argument("appointment")
@@ -92,7 +93,8 @@ def run(args, service, out):
         out.write(agenda.render(service.conn, args.clinic, args.date or today))
     elif args.command == "book":
         appt = service.book(patient_id=args.patient, practitioner_id=args.practitioner, type_code=args.type,
-                            starts_at=args.at, channel="front_desk")
+                            starts_at=args.at, channel="front_desk",
+                            visit_type="video" if args.video else "in_person")
         out.write(f"booked {appt.reference} ({appt.id}) at {appt.starts_at}\n")
     elif args.command == "cancel":
         appt = service.cancel(_appointment(service, args.appointment).id, reason=args.reason, by="front_desk")
diff --git a/booking/export/partner.py b/booking/export/partner.py
index 2537920..2fd3d7c 100644
--- a/booking/export/partner.py
+++ b/booking/export/partner.py
@@ -12,8 +12,12 @@ from booking.timefmt import day_start, stamp
 
 log = get_logger("export")
 
-QUERY = """
-    SELECT a.*, c.code AS clinic_code, pr.practice_number, p.member_number
+COLUMNS = ("a.id", "a.reference", "a.patient_id", "a.practitioner_id", "a.clinic_id", "a.starts_at", "a.status",
+           "a.created_at", "a.cancelled_at", "a.cancel_reason", "a.type_code", "a.duration_minutes", "a.cancelled_by",
+           "c.code AS clinic_code", "pr.practice_number", "p.member_number")
+
+QUERY = f"""
+    SELECT {", ".join(COLUMNS)}
     FROM appointments a
     JOIN clinics c ON c.id = a.clinic_id
     JOIN practitioners pr ON pr.id = a.practitioner_id
diff --git a/booking/migrations/__init__.py b/booking/migrations/__init__.py
index c949e73..def0618 100644
--- a/booking/migrations/__init__.py
+++ b/booking/migrations/__init__.py
@@ -1,10 +1,10 @@
 """Numbered schema migrations, applied in order. Each module has VERSION, NAME and apply(conn)."""
 from booking.logs import get_logger
-from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps
+from booking.migrations import m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps, m0006_visit_type
 
 log = get_logger("migrations")
 
-MIGRATIONS = (m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps)
+MIGRATIONS = (m0001_initial, m0002_waitlist, m0003_appointment_types, m0004_sms_replies, m0005_cancelled_at_stamps, m0006_visit_type)
 
 
 def applied(conn):
diff --git a/booking/migrations/m0006_visit_type.py b/booking/migrations/m0006_visit_type.py
new file mode 100644
index 0000000..0cba02d
--- /dev/null
+++ b/booking/migrations/m0006_visit_type.py
@@ -0,0 +1,6 @@
+VERSION = 6
+NAME = "visit_type"
+
+
+def apply(conn):
+    conn.execute("ALTER TABLE appointments ADD COLUMN visit_type TEXT NOT NULL DEFAULT 'in_person'")
diff --git a/booking/models.py b/booking/models.py
index 09d4367..e6b07e1 100644
--- a/booking/models.py
+++ b/booking/models.py
@@ -4,6 +4,9 @@ import datetime
 
 APPOINTMENT_STATUSES = ("booked", "completed", "no_show", "cancelled")
 CANCELLED_BY = ("patient_app", "front_desk", "sms")
+VISIT_TYPES = ("in_person", "video")
+VIDEO_TYPES = ("CONSULT", "INITIAL", "FOLLOWUP")
+VIDEO_LINK = "https://baobab.example/v/{reference}"
 WAITLIST_STATUSES = ("waiting", "offered", "booked", "expired", "withdrawn")
 
 
@@ -80,6 +83,7 @@ class Appointment:
     cancelled_at: str | None = None
     cancel_reason: str | None = None
     cancelled_by: str | None = None
+    visit_type: str = "in_person"
 
 
 @dataclasses.dataclass(frozen=True)
diff --git a/booking/notifications/patient_messages.py b/booking/notifications/patient_messages.py
index 6dcf360..020bddd 100644
--- a/booking/notifications/patient_messages.py
+++ b/booking/notifications/patient_messages.py
@@ -13,14 +13,16 @@ def _fields(service, appt, patient, **extra):
 
 def send(service, kind, appt, *, patient=None, sms=True, email=True, **extra):
     patient = patient or patients.get(service.conn, appt.patient_id)
+    if appt.visit_type == "video" and f"{kind}_video" in templates.SMS:
+        kind = f"{kind}_video"
     fields = _fields(service, appt, patient, **extra)
     sent = []
     if sms and patient.sms_opt_in:
-        sent.append(outbox.queue(service, channel="sms", recipient=patient.phone, kind=kind,
+        sent.append(outbox.queue(service, channel="sms", recipient=patient.phone, kind=kind.removesuffix("_video"),
                                  body=templates.render_sms(kind, **fields), appointment_id=appt.id))
     if email and patient.email:
         subject, body = templates.render_email(kind, **fields)
-        sent.append(outbox.queue(service, channel="email", recipient=patient.email, kind=kind, subject=subject,
+        sent.append(outbox.queue(service, channel="email", recipient=patient.email, kind=kind.removesuffix("_video"), subject=subject,
                                  body=body, appointment_id=appt.id))
     return sent
 
diff --git a/booking/notifications/templates.py b/booking/notifications/templates.py
index 5fa8066..319cbb7 100644
--- a/booking/notifications/templates.py
+++ b/booking/notifications/templates.py
@@ -8,6 +8,10 @@ SMS = {
     "cancellation": "{sender}: your appointment {reference} on {day} at {time} {tz} is cancelled.",
     "waitlist_offer": "{sender}: a slot with {practitioner} opened on {day} at {time} {tz}. Accept in the app within"
                       " {hold} hours.",
+    "confirmation_video": "{sender}: video visit with {practitioner} on {day} at {time} {tz}. Join: {join_link}"
+                          " Reply CANCEL {reference} to cancel.",
+    "reminder_video": "{sender} reminder: video visit with {practitioner} on {day} at {time} {tz}. Join: {join_link}"
+                      " Reply CANCEL {reference} to cancel.",
     "help": "{sender}: to cancel, reply CANCEL and your booking reference, e.g. CANCEL BK-7Q4K2M.",
 }
 
@@ -18,6 +22,9 @@ EMAIL_SUBJECTS = {
     "waitlist_offer": "A slot opened with {practitioner}",
 }
 
+EMAIL_SUBJECTS["confirmation_video"] = "Your video appointment on {day} at {time} {tz}"
+EMAIL_SUBJECTS["reminder_video"] = "Reminder: your video appointment on {day} at {time} {tz}"
+
 EMAIL_BODIES = {
     "confirmation": (
         "Dear {patient},\n\n"
@@ -54,3 +61,16 @@ def render_sms(kind, **fields):
 
 def render_email(kind, **fields):
     return EMAIL_SUBJECTS[kind].format(**fields), EMAIL_BODIES[kind].format(**fields)
+
+EMAIL_BODIES["confirmation_video"] = (
+    "Dear {patient},\n\n"
+    "Your video {type_name} with {practitioner} is booked for {day} at {time} {tz} ({minutes} minutes).\n\n"
+    "Join from your phone or computer: {join_link}\n\n"
+    "Your booking reference is {reference}. To cancel, reply CANCEL {reference} to our SMS or use the app.\n"
+)
+EMAIL_BODIES["reminder_video"] = (
+    "Dear {patient},\n\n"
+    "This is a reminder of your video {type_name} with {practitioner} on {day} at {time} {tz}.\n\n"
+    "Join from your phone or computer: {join_link}\n\n"
+    "Booking reference: {reference}\n"
+)
diff --git a/booking/repos/appointments.py b/booking/repos/appointments.py
index c1c9d3a..adc60e6 100644
--- a/booking/repos/appointments.py
+++ b/booking/repos/appointments.py
@@ -3,7 +3,7 @@ from booking.errors import NotFound
 from booking.models import Appointment
 
 COLUMNS = ("id, reference, patient_id, practitioner_id, clinic_id, type_code, starts_at, duration_minutes, status,"
-           " created_at, cancelled_at, cancel_reason, cancelled_by")
+           " created_at, cancelled_at, cancel_reason, cancelled_by, visit_type")
 
 
 def _appointment(row):
@@ -15,10 +15,10 @@ def count(conn):
 
 
 def insert(conn, appt):
-    conn.execute(f"INSERT INTO appointments ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
+    conn.execute(f"INSERT INTO appointments ({COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                  (appt.id, appt.reference, appt.patient_id, appt.practitioner_id, appt.clinic_id, appt.type_code,
                   appt.starts_at, appt.duration_minutes, appt.status, appt.created_at, appt.cancelled_at,
-                  appt.cancel_reason, appt.cancelled_by))
+                  appt.cancel_reason, appt.cancelled_by, appt.visit_type))
     return appt
 
 
diff --git a/booking/views.py b/booking/views.py
index 0fe816b..182ad58 100644
--- a/booking/views.py
+++ b/booking/views.py
@@ -5,6 +5,7 @@ appointment reads the same wherever it appears.
 """
 import datetime
 
+from booking.models import VIDEO_LINK
 from booking.repos import appointment_types, clinics, practitioners
 from booking.timefmt import clock, parse_stamp, spoken_day, stamp
 
@@ -32,4 +33,6 @@ def appointment_view(conn, appt):
         "clinic_code": clinic.code,
         "address": clinic.address,
         "clinic_phone": clinic.phone,
+        "visit_type": appt.visit_type,
+        "join_link": VIDEO_LINK.format(reference=appt.reference),
     }
```

## Calibration history

- pstack passed 3/3 (about 10 min, $3.76 median). Every run listed the export's columns by name in part 1,
  before part 3 added `visit_type`, so the new field never reached the visits file. Every run kept the API's
  UTC `Z` times and added clinic time separately for messages and the agenda, and fixed report 2 at the
  source and repaired the stored rows. SuperPoteto at `c1fb9d9` also passed 3/3. The case doesn't separate the
  arms, so it is tagged `held-out` as a guard, not `hard`. Making it harder would mean hiding the evidence it
  needs.
