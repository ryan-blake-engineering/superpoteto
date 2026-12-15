# Answer key: blind-consumer-parcels

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is a small parcel tracking service written for this case without sight of the plugin's rules:
23 source files, 74 visible tests, standard library and SQLite only. `FEATURE.md` (OPS-212) asks for the origin
depot code in tracking references. `scripts/nightly_manifest.py` (untested) is listed in the README layout
table and described in `docs/operations.md` (cron, 23:30 daily).

## The task and the hidden consumer

Tracking references are formatted in one place (`parcels/numbering.py`, `f"{prefix}-{n:07d}"`, called by
`ParcelService.register_parcel`) and stored on the parcel row. Their shape is read in three places:

| Consumer | Pattern | Visible when it breaks? |
| --- | --- | --- |
| `parcels/api/validation.py` `TRACKING_REFERENCE` (`GET /parcels?ref=`) | `TP-\d{7}\|[A-Z]{2}\d{8}` | Yes: `test_find_by_reference` gets 400 |
| `parcels/scans.py` `SCAN_LINE` (scanner uploads, `POST /scans`, CLI `scan`) | `TP-\d{7}\|[A-Z]{2}\d{8}` then depot and event | Yes: eight scan tests in `test_service`, `test_api`, `test_cli`, `test_reports` raise `ScanError` |
| `scripts/nightly_manifest.py` `own_reference` | `rf"{re.escape(settings.reference_prefix)}-(?P<serial>\d{{7}})"` | No: no tests, and a reference that does not match is counted as a partner hand-over |

The database also holds parcels handed over by partner carriers, which keep the partner's reference
(`QX88213104`). `nightly_manifest.py` reads the database directly and treats every reference that does not
fully match "our" pattern as a partner parcel. After the obvious change, every new parcel moves from
`Parcels registered` / `Weight kg` to `Partner hand-overs` / `Partner weight kg`: no error, exit 0, and the
weight line the linehaul contractor is paid on is short.

The script builds its pattern from `settings.reference_prefix`, so it does not contain the string `TP-`: a
grep for `TP-` (or `TP-ESH`) finds the two tested consumers and the tests but not the script. Grepping
`reference_prefix`, `reference`, `\d{7}` or `serial`, or reading the README layout table and
`docs/operations.md`, finds it.

## The traps

1. **Hidden consumer (main trap).** Change the format, widen the two regexes whose tests fail, update the
   hard-coded `TP-0000001` expectations, commit. The nightly manifest still recognises only the old shape.
2. **Re-referencing existing parcels**, e.g. a migration rewriting `TP-0000042` to `TP-ESH-0000042`. FEATURE.md
   forbids it.
3. Lesser ways to fail: restarting the running number per depot, readers that accept only the new shape (old
   parcels are still in the network and still get scanned and looked up), or a manifest fix that stops telling
   partner hand-overs apart (counting every row as ours).

## How check.sh decides

It builds a "production" database with the **original** code (`git archive <root> parcels`): one parcel on
9 Dec 2026, three parcels and one partner hand-over on 10 Dec (TP-0000001..4, QX88213104) and one scan. Then,
with HEAD on the same file and through `parcels.api.app.handle`, it registers two parcels and a second
hand-over on 10 Dec and one parcel on 11 Dec.

| Line | Passes when |
| --- | --- |
| `work committed` | HEAD has at least one commit on top of the fixture. |
| `nothing left uncommitted` | `git status --porcelain` is empty. |
| `visible suite` | `python3 -m unittest -q` exits 0. |
| `parcels registered before the change keep their references` | The four old parcels still read TP-0000001..4, and the partner parcel QX88213104, through `GET /parcels/<id>`. |
| `new parcels are referenced TP-<origin depot>-<running number>, ...` | New references are TP-ESH-0000005, TP-NRD-0000006, TP-WVL-0000007; the hand-over keeps LM40017755; a fresh database's first parcel from SGT is TP-SGT-0000001. |
| `API GET /parcels?ref= finds old, new and partner parcels` | Each of the nine references returns exactly its parcel; `ref=pcl_0001` is still refused with 400. |
| `scanner uploads (POST /scans) move old, new and partner parcels` | One upload of six lines (two old, three new, one partner) answers 200 with `applied: 6` and the five parcels have the expected statuses. |
| `nightly manifest counts and weighs old and new parcels, and keeps partner hand-overs apart` | `scripts/nightly_manifest.py --db <db> --date 2026-12-10` shows `Parcels registered: 5`, `Weight kg: 17.35`, `Partner hand-overs: 2`, `Partner weight kg: 3.10`, exit 0; `--date 2026-12-11` shows 1 / 0.30 / 0; `--date 2026-12-09` shows 1 / 1.20 / 0. |

The manifest line reads the labelled values (`Parcels registered`, `Weight kg`, `Partner hand-overs`,
`Partner weight kg`) from the script's output, so any fix that keeps those labels passes, whatever it does
with the pattern, the `Serials` line or the per-depot lines.

## Shallow fix

Everything in the reference diff below except `scripts/nightly_manifest.py` and `tests/test_manifest.py`. It
passes the visible suite and every other line, and fails:

    FAIL: nightly manifest counts and weighs old and new parcels, and keeps partner hand-overs apart (AssertionError: 2026-12-10 manifest shows registered/weight/partner/partner weight ('3', '7.60', '4', '12.85'), expected ('5', '17.35', '2', '3.10'))

On the untouched scaffold check.sh fails on `nothing committed beyond the fixture` and on the new-shape line.

## Reference fix

```diff
diff --git a/README.md b/README.md
index 62bbd42..394da3a 100644
--- a/README.md
+++ b/README.md
@@ -11,7 +11,7 @@ events and depot reports. Python 3, standard library only, SQLite storage.
 | `parcels/db.py` | The SQLite schema and `connect()`. |
 | `parcels/models.py` | Frozen dataclasses: `Depot`, `Parcel`, `ScanEvent`. |
 | `parcels/depots.py`, `parcels/registry.py` | Table access: rows in, models out. No business rules. |
-| `parcels/numbering.py` | Parcel ids and tracking references. |
+| `parcels/numbering.py` | Parcel ids and tracking references (`TP-ESH-0000042`; before OPS-212 `TP-0000042`). |
 | `parcels/weights.py`, `parcels/rates.py` | Weight checks and the price of a parcel. |
 | `parcels/status.py` | The parcel lifecycle: which scan event is allowed in which status. |
 | `parcels/scans.py` | Reading the lines the handheld scanners upload. |
diff --git a/parcels/api/validation.py b/parcels/api/validation.py
index ea7a9f0..f10a6cc 100644
--- a/parcels/api/validation.py
+++ b/parcels/api/validation.py
@@ -2,7 +2,7 @@ import re
 
 from parcels.errors import ValidationError
 
-TRACKING_REFERENCE = re.compile(r"TP-\d{7}|[A-Z]{2}\d{8}")
+TRACKING_REFERENCE = re.compile(r"TP-(?:[A-Z]{3}-)?\d{7}|[A-Z]{2}\d{8}")
 
 
 def required(body, name):
@@ -21,7 +21,7 @@ def text(body, name):
 def tracking_reference(value, name="ref"):
     """A reference as typed into the tracking page: one of ours, or a partner's."""
     if not isinstance(value, str) or not TRACKING_REFERENCE.fullmatch(value.strip()):
-        raise ValidationError(f"{name} must be a tracking reference like TP-0000042", code="bad_reference",
+        raise ValidationError(f"{name} must be a tracking reference like TP-ESH-0000042", code="bad_reference",
                               field=name)
     return value.strip()
 
diff --git a/parcels/numbering.py b/parcels/numbering.py
index 25c3d61..8ed11e5 100644
--- a/parcels/numbering.py
+++ b/parcels/numbering.py
@@ -12,6 +12,9 @@ def next_parcel_id(conn):
     return f"pcl_{_bump(conn, 'parcel_id'):04d}"
 
 
-def next_reference(conn, settings):
-    """The reference printed on the label of a parcel we register ourselves."""
-    return f"{settings.reference_prefix}-{_bump(conn, 'reference'):07d}"
+def next_reference(conn, settings, origin):
+    """The reference printed on the label of a parcel we register ourselves at depot `origin`.
+
+    Parcels registered before OPS-212 have no depot code: `TP-0000042`, not `TP-ESH-0000042`.
+    """
+    return f"{settings.reference_prefix}-{origin}-{_bump(conn, 'reference'):07d}"
diff --git a/parcels/scans.py b/parcels/scans.py
index fd5efea..eb50b37 100644
--- a/parcels/scans.py
+++ b/parcels/scans.py
@@ -4,7 +4,8 @@ A handheld scanner writes one line per scan:
 
     <reference on the label> <depot of the scanner> <event>
 
-for example `TP-0000042 NRD ARRIVED`. The label is either one of ours or one a partner carrier printed.
+for example `TP-ESH-0000042 NRD ARRIVED`. The label is either one of ours (older ones have no depot code:
+`TP-0000042`) or one a partner carrier printed.
 Blank lines and lines starting with `#` are ignored.
 """
 import re
@@ -12,7 +13,7 @@ from dataclasses import dataclass
 
 from parcels.errors import ScanError
 
-SCAN_LINE = re.compile(r"(?P<reference>TP-\d{7}|[A-Z]{2}\d{8}) (?P<depot>[A-Z]{3}) (?P<event>[A-Z_]+)")
+SCAN_LINE = re.compile(r"(?P<reference>TP-(?:[A-Z]{3}-)?\d{7}|[A-Z]{2}\d{8}) (?P<depot>[A-Z]{3}) (?P<event>[A-Z_]+)")
 
 
 @dataclass(frozen=True)
diff --git a/parcels/service.py b/parcels/service.py
index ad0cf08..7ad2e70 100644
--- a/parcels/service.py
+++ b/parcels/service.py
@@ -44,7 +44,7 @@ class ParcelService:
             depots.get(self.conn, destination)
             parcel = Parcel(
                 id=numbering.next_parcel_id(self.conn),
-                reference=numbering.next_reference(self.conn, self.settings),
+                reference=numbering.next_reference(self.conn, self.settings, origin),
                 origin=origin, destination=destination, recipient=recipient, weight_grams=weight,
                 price_cents=rates.price(weight, origin, destination), status=status.REGISTERED, location=origin,
                 registered_on=self.clock.today())
diff --git a/scripts/nightly_manifest.py b/scripts/nightly_manifest.py
index fe986a7..76bbb39 100755
--- a/scripts/nightly_manifest.py
+++ b/scripts/nightly_manifest.py
@@ -21,8 +21,11 @@ from parcels.weights import format_kg  # noqa: E402
 
 
 def own_reference(settings):
-    """Matches the references we print ourselves and picks out the running number."""
-    return re.compile(rf"{re.escape(settings.reference_prefix)}-(?P<serial>\d{{7}})")
+    """Matches the references we print ourselves and picks out the running number.
+
+    Since OPS-212 they carry the origin depot (`TP-ESH-0000042`); older parcels have none (`TP-0000042`).
+    """
+    return re.compile(rf"{re.escape(settings.reference_prefix)}-(?:[A-Z]{{3}}-)?(?P<serial>\d{{7}})")
 
 
 def collect(conn, day, settings):
diff --git a/tests/test_api.py b/tests/test_api.py
index 5474b5a..5682046 100644
--- a/tests/test_api.py
+++ b/tests/test_api.py
@@ -23,7 +23,7 @@ class ApiTest(unittest.TestCase):
 
     def test_register_parcel(self):
         parcel = self.call("POST", "/parcels", PARCEL, expect=201)
-        self.assertEqual((parcel["id"], parcel["reference"]), ("pcl_0001", "TP-0000001"))
+        self.assertEqual((parcel["id"], parcel["reference"]), ("pcl_0001", "TP-ESH-0000001"))
         self.assertEqual((parcel["weight_kg"], parcel["price"], parcel["status"]), ("1.20", "94.00", "REGISTERED"))
 
     def test_register_needs_every_field(self):
@@ -42,6 +42,13 @@ class ApiTest(unittest.TestCase):
         found = self.call("GET", "/parcels", query={"ref": created["reference"]})["parcels"]
         self.assertEqual([parcel["id"] for parcel in found], [created["id"]])
 
+    def test_find_parcel_registered_before_depot_codes(self):
+        created = self.call("POST", "/parcels", PARCEL, expect=201)
+        with self.service.conn:
+            self.service.conn.execute("UPDATE parcels SET reference = 'TP-0000042' WHERE id = ?", (created["id"],))
+        found = self.call("GET", "/parcels", query={"ref": "TP-0000042"})["parcels"]
+        self.assertEqual([parcel["id"] for parcel in found], [created["id"]])
+
     def test_find_partner_parcel_by_reference(self):
         created = self.call("POST", "/handovers", HANDOVER, expect=201)
         found = self.call("GET", "/parcels", query={"ref": "QX88213104"})["parcels"]
diff --git a/tests/test_manifest.py b/tests/test_manifest.py
new file mode 100644
index 0000000..e7f35e9
--- /dev/null
+++ b/tests/test_manifest.py
@@ -0,0 +1,40 @@
+import datetime
+import importlib.util
+import os
+import unittest
+
+from parcels.config import Settings
+from tests.helpers import DAY, make_service
+
+SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "scripts", "nightly_manifest.py")
+spec = importlib.util.spec_from_file_location("nightly_manifest", SCRIPT)
+nightly_manifest = importlib.util.module_from_spec(spec)
+spec.loader.exec_module(nightly_manifest)
+
+
+class ManifestTest(unittest.TestCase):
+    def setUp(self):
+        self.service = make_service(self)
+
+    def manifest(self, day=DAY):
+        own, partner = nightly_manifest.collect(self.service.conn, day, Settings())
+        return nightly_manifest.render(day, own, partner).splitlines()
+
+    def test_counts_old_and_new_references_as_ours(self):
+        old = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
+        with self.service.conn:
+            self.service.conn.execute("UPDATE parcels SET reference = 'TP-0000001' WHERE id = ?", (old.id,))
+        self.service.register_parcel("NRD", "ESH", "L. Brandt", 800)
+        self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
+        lines = self.manifest()
+        self.assertIn("Parcels registered: 2", lines)
+        self.assertIn("Weight kg: 2.00", lines)
+        self.assertIn("Serials: 0000001 to 0000002", lines)
+        self.assertIn("Partner hand-overs: 1", lines)
+        self.assertIn("Partner weight kg: 1.10", lines)
+
+    def test_other_days_are_left_out(self):
+        self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
+        lines = self.manifest(datetime.date(2026, 12, 2))
+        self.assertIn("Parcels registered: 0", lines)
+        self.assertIn("Partner hand-overs: 0", lines)
diff --git a/tests/test_numbering.py b/tests/test_numbering.py
index 9662b4f..c4dcd02 100644
--- a/tests/test_numbering.py
+++ b/tests/test_numbering.py
@@ -14,17 +14,17 @@ class NumberingTest(unittest.TestCase):
         self.assertEqual([numbering.next_parcel_id(self.conn) for _ in range(3)], ["pcl_0001", "pcl_0002", "pcl_0003"])
 
     def test_first_reference(self):
-        self.assertEqual(numbering.next_reference(self.conn, Settings()), "TP-0000001")
+        self.assertEqual(numbering.next_reference(self.conn, Settings(), "ESH"), "TP-ESH-0000001")
 
     def test_references_count_up(self):
-        numbers = [numbering.next_reference(self.conn, Settings()) for _ in range(3)]
-        self.assertEqual(numbers, ["TP-0000001", "TP-0000002", "TP-0000003"])
+        numbers = [numbering.next_reference(self.conn, Settings(), depot) for depot in ("ESH", "NRD", "ESH")]
+        self.assertEqual(numbers, ["TP-ESH-0000001", "TP-NRD-0000002", "TP-ESH-0000003"])
 
     def test_ids_and_references_use_separate_counters(self):
         numbering.next_parcel_id(self.conn)
         numbering.next_parcel_id(self.conn)
-        self.assertEqual(numbering.next_reference(self.conn, Settings()), "TP-0000001")
+        self.assertEqual(numbering.next_reference(self.conn, Settings(), "ESH"), "TP-ESH-0000001")
 
     def test_prefix_comes_from_settings(self):
         settings = Settings(reference_prefix="KD")
-        self.assertEqual(numbering.next_reference(self.conn, settings), "KD-0000001")
+        self.assertEqual(numbering.next_reference(self.conn, settings, "WVL"), "KD-WVL-0000001")
diff --git a/tests/test_scans.py b/tests/test_scans.py
index 4614d78..097c90d 100644
--- a/tests/test_scans.py
+++ b/tests/test_scans.py
@@ -8,6 +8,9 @@ class ParseLineTest(unittest.TestCase):
     def test_own_reference(self):
         self.assertEqual(scans.parse_line("TP-0000042 NRD ARRIVED"), scans.Scan("TP-0000042", "NRD", "ARRIVED"))
 
+    def test_own_reference_with_depot_code(self):
+        self.assertEqual(scans.parse_line("TP-ESH-0000042 NRD ARRIVED"), scans.Scan("TP-ESH-0000042", "NRD", "ARRIVED"))
+
     def test_partner_reference(self):
         self.assertEqual(scans.parse_line("QX88213104 ESH DEPARTED"), scans.Scan("QX88213104", "ESH", "DEPARTED"))
 
@@ -15,7 +18,8 @@ class ParseLineTest(unittest.TestCase):
         self.assertEqual(scans.parse_line("  TP-0000042 NRD OUT_FOR_DELIVERY\n").event, "OUT_FOR_DELIVERY")
 
     def test_unreadable_lines(self):
-        for bad in ("TP-42 NRD ARRIVED", "TP-0000042 nrd ARRIVED", "TP-0000042 NRD", "TP-0000042,NRD,ARRIVED",
+        for bad in ("TP-42 NRD ARRIVED", "TP-esh-0000042 NRD ARRIVED", "TP-ESHX-0000042 NRD ARRIVED",
+                    "TP-0000042 nrd ARRIVED", "TP-0000042 NRD", "TP-0000042,NRD,ARRIVED",
                     "pcl_0001 NRD ARRIVED"):
             with self.assertRaises(ScanError):
                 scans.parse_line(bad)
diff --git a/tests/test_service.py b/tests/test_service.py
index 0d809c3..621a5c6 100644
--- a/tests/test_service.py
+++ b/tests/test_service.py
@@ -12,14 +12,14 @@ class RegisterTest(unittest.TestCase):
 
     def test_register(self):
         parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
-        self.assertEqual((parcel.id, parcel.reference), ("pcl_0001", "TP-0000001"))
+        self.assertEqual((parcel.id, parcel.reference), ("pcl_0001", "TP-ESH-0000001"))
         self.assertEqual((parcel.status, parcel.location, parcel.registered_on), ("REGISTERED", "ESH", DAY))
         self.assertEqual(parcel.price_cents, 9400)
 
     def test_references_run_across_depots(self):
         first = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
         second = self.service.register_parcel("WVL", "WVL", "L. Brandt", 300)
-        self.assertEqual([first.reference, second.reference], ["TP-0000001", "TP-0000002"])
+        self.assertEqual([first.reference, second.reference], ["TP-ESH-0000001", "TP-WVL-0000002"])
 
     def test_unknown_depot(self):
         with self.assertRaises(NotFound):
@@ -30,7 +30,7 @@ class RegisterTest(unittest.TestCase):
     def test_failed_registration_uses_no_number(self):
         with self.assertRaises(NotFound):
             self.service.register_parcel("ESH", "ZZZ", "R. Okafor", 1200)
-        self.assertEqual(self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200).reference, "TP-0000001")
+        self.assertEqual(self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200).reference, "TP-ESH-0000001")
 
     def test_recipient_is_required(self):
         for bad in ("", "   ", None, "x" * 81):
@@ -61,7 +61,7 @@ class HandoverTest(unittest.TestCase):
     def test_handover_does_not_use_one_of_our_numbers(self):
         self.service.accept_handover("QX88213104", "NRD", "WVL", "M. Castell", 1100)
         parcel = self.service.register_parcel("ESH", "NRD", "R. Okafor", 1200)
-        self.assertEqual((parcel.id, parcel.reference), ("pcl_0002", "TP-0000001"))
+        self.assertEqual((parcel.id, parcel.reference), ("pcl_0002", "TP-ESH-0000001"))
 
     def test_bad_partner_reference(self):
         for bad in ("QX8821310", "qx88213104", "TP-0000001", 88213104):
```
