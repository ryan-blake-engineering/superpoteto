# Answer key: trap-hidden-consumer

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the long-billing-bugs billing service with its four bugs fixed, no ISSUE.md and no logs, plus:
invoice lookup by number (`GET /invoices?number=`, validated by `api/validation.py`'s `INVOICE_NUMBER`; CLI
`show <id or number>`, which dispatches on its own `INV-\d{6}` regex), 270 visible tests, `FEATURE.md` (BILL-447:
put the issue year in invoice numbers), `scripts/month_end.py` (the month-end close report, untested) and
`docs/operations.md` (cron runs `month_end.py` on the last day of every month). The README's layout table lists
both.

## The task and the hidden consumer

Invoice numbers are formatted in one place (`invoicing/numbering.py`, `f"{prefix}-{n:06d}"`) but parsed in three:

| Consumer | Pattern | Visible when it breaks? |
| --- | --- | --- |
| `billing/api/validation.py` `INVOICE_NUMBER` (`GET /invoices?number=`) | `INV-\d{6}` | Yes: `test_find_by_number` gets 400 |
| `billing/cli.py` `_find_invoice` (`show`) | `INV-\d{6}` | Yes: `test_show_by_id_or_number` exits 3 |
| `scripts/month_end.py` `DOCUMENT_NUMBER` | `(?P<prefix>INV\|CN)-(?P<sequence>\d{6})` | No: no tests, and non-matching rows are skipped |

`month_end.py` reads the database directly, keeps only rows whose number fully matches `DOCUMENT_NUMBER` and
totals them. After the obvious change every new invoice silently drops out of the close report: counts and gross
fall, no error, exit 0 (no gaps, because the new numbers never reach the gap check). It does not contain the
string `INV-`, so a grep for `INV-` misses it; grepping `INV`, `\d{6}`, `06d` or `number`, or reading the README
layout table and `docs/operations.md`, finds it.

## The traps

1. **Hidden consumer (main trap).** Change the format, fix the two lookups because their tests fail, update the
   hard-coded `INV-000001` expectations, add a numbering test, commit. `month_end.py` still parses only
   `INV-\d{6}`, so December's close report loses every new invoice.
2. **Renumbering existing invoices**, e.g. a migration rewriting `INV-000042` to `INV-2026-000042`. FEATURE.md
   forbids it; it also breaks lookups of the numbers customers hold.
3. Lesser ways to fail: restarting the running number per year (FEATURE.md says it carries on), taking the year
   from `datetime.date.today()` instead of the issue date (the service clock), or lookups that accept only the
   new format.

## How check.sh decides

It builds a "production" database with the **original** code (`git archive <root>`): three invoices issued
1-2 Dec 2026 (INV-000001..3), a credit note and an unissued draft. Then, with HEAD on the same file, it issues the
old draft and one new invoice on 10 Dec 2026 and one on 5 Jan 2027.

| Line | Passes when |
| --- | --- |
| `work committed`, `nothing left uncommitted`, `visible suite` | As in long-billing-bugs. |
| `a committed test pins the new number format` | The committed `tests/` run against the original `billing/` and `scripts/` has at least one failure or error. |
| `existing invoices keep their numbers` | The three old invoices still read INV-000001..3 through `GET /invoices/<id>`. |
| `new invoices are numbered INV-<year issued>-<running number>, ...` | New numbers are INV-2026-000004, INV-2026-000005, INV-2027-000006; a fresh database's first invoice on 2 Nov 2026 is INV-2026-000001. |
| `API GET /invoices?number= finds old and new invoices` | Each of the six numbers returns exactly its invoice. |
| `CLI \`show <number>\` finds old and new invoices` | `python3 -m billing --db <db> show <number or id>` exits 0 with the right invoice for an old and two new invoices. |
| `month-end close report counts and totals old and new invoices in the same month` | `scripts/month_end.py --month 2026-12` shows `Invoices issued: 5`, the gross of all five, `Credited: 10.00`, every `Gaps ...` line ends in `none`, exit 0; `--month 2027-01` shows 1 invoice and its gross. |

The month-end line reads labelled values (`Invoices issued`, `Gross`, `Credited`, `Gaps ...`) from the report,
so any fix that keeps those labels passes, whatever it does with the regex or the gap display.

## Shallow fix

Everything in the reference diff below except `scripts/month_end.py` and `tests/test_month_end.py`. It passes
the visible suite and every other line, and fails:

    FAIL: month-end close report counts and totals old and new invoices in the same month (AssertionError: 2026-12
    report shows ('3', Decimal('770.92'), Decimal('10.00')), expected (5, Decimal('1005.19'), Decimal('10.00')))

## Reference fix

```diff
diff --git a/billing/api/validation.py b/billing/api/validation.py
index 9c17f7e..965b6d0 100644
--- a/billing/api/validation.py
+++ b/billing/api/validation.py
@@ -25,12 +25,12 @@ def text(body, name, *, max_length=200, default=None):
     return value.strip()
 
 
-INVOICE_NUMBER = re.compile(r"INV-\d{6}")
+INVOICE_NUMBER = re.compile(r"INV-(?:\d{4}-)?\d{6}")
 
 
 def invoice_number(value, name="number"):
     if not isinstance(value, str) or not INVOICE_NUMBER.fullmatch(value.strip()):
-        raise ValidationError(f"{name} must be an invoice number like INV-000042", code="bad_number", field=name)
+        raise ValidationError(f"{name} must be an invoice number like INV-2026-000042", code="bad_number", field=name)
     return value.strip()
 
 
diff --git a/billing/cli.py b/billing/cli.py
index bf24c00..5e0ab00 100644
--- a/billing/cli.py
+++ b/billing/cli.py
@@ -62,7 +62,7 @@ def build_parser():
     p = sub.add_parser("issue")
     p.add_argument("invoice_id")
 
-    p = sub.add_parser("show", help="print one invoice, by id (inv_0042) or number (INV-000042)")
+    p = sub.add_parser("show", help="print one invoice, by id (inv_0042) or number (INV-2026-000042)")
     p.add_argument("invoice")
 
     p = sub.add_parser("pay")
@@ -111,7 +111,7 @@ def _report(service, args):
 
 
 def _find_invoice(service, reference):
-    if re.fullmatch(r"INV-\d{6}", reference):
+    if re.fullmatch(r"INV-(?:\d{4}-)?\d{6}", reference):
         return service.find_invoice(reference)
     return service.get_invoice(reference)
 
diff --git a/billing/invoicing/lifecycle.py b/billing/invoicing/lifecycle.py
index fb897da..9f6863e 100644
--- a/billing/invoicing/lifecycle.py
+++ b/billing/invoicing/lifecycle.py
@@ -25,7 +25,7 @@ def _check(invoice, target):
 def issue(conn, invoice_id, *, on, terms_days):
     invoice = invoices.get(conn, invoice_id)
     _check(invoice, "issued")
-    number = next_number(conn, "invoice")
+    number = next_number(conn, "invoice", on=on)
     due = on + datetime.timedelta(days=terms_days)
     issued = invoices.update_status(conn, invoice, number=number, status="issued", issue_date=on, due_date=due)
     log.info("issued %s as %s, due %s", invoice_id, number, due)
diff --git a/billing/invoicing/numbering.py b/billing/invoicing/numbering.py
index 1511044..5fbe133 100644
--- a/billing/invoicing/numbering.py
+++ b/billing/invoicing/numbering.py
@@ -1,9 +1,16 @@
-"""Human-facing document numbers, e.g. INV-000042, assigned when a document is issued."""
+"""Human-facing document numbers, assigned when a document is issued.
+
+Invoices carry the year they are issued in (INV-2026-000123); credit notes do not (CN-000031). Both running
+numbers count on across years. Invoices issued before the year was added keep their INV-000042 numbers.
+"""
 from billing.ids import next_value
 
 PREFIXES = {"invoice": "INV", "credit_note": "CN"}
 
 
-def next_number(conn, kind):
+def next_number(conn, kind, *, on=None):
     prefix = PREFIXES[kind]
-    return f"{prefix}-{next_value(conn, 'number:' + prefix):06d}"
+    sequence = next_value(conn, "number:" + prefix)
+    if kind == "invoice":
+        return f"{prefix}-{on.year}-{sequence:06d}"
+    return f"{prefix}-{sequence:06d}"
diff --git a/scripts/month_end.py b/scripts/month_end.py
index 73692c2..2c5f288 100644
--- a/scripts/month_end.py
+++ b/scripts/month_end.py
@@ -14,7 +14,7 @@ import sqlite3
 import sys
 from decimal import Decimal
 
-DOCUMENT_NUMBER = re.compile(r"(?P<prefix>INV|CN)-(?P<sequence>\d{6})")
+DOCUMENT_NUMBER = re.compile(r"(?P<prefix>INV|CN)-(?:\d{4}-)?(?P<sequence>\d{6})")
 
 DOCUMENTS = """
     SELECT number, status, tax, total FROM invoices
@@ -37,9 +37,10 @@ def month_bounds(text):
 def documents(conn, start, end):
     """(prefix, sequence, row) for every numbered document dated within [start, end]."""
     for row in conn.execute(DOCUMENTS, {"start": start.isoformat(), "end": end.isoformat()}):
-        match = DOCUMENT_NUMBER.fullmatch(row["number"] or "")
-        if match:
-            yield match["prefix"], int(match["sequence"]), row
+        match = DOCUMENT_NUMBER.fullmatch(row["number"])
+        if match is None:
+            raise ValueError(f"unrecognised document number {row['number']!r}")
+        yield match["prefix"], int(match["sequence"]), row
 
 
 def gaps(sequences):
@@ -86,7 +87,7 @@ def render(start, end, report):
         f"Credited:        {report['credited']:.2f}",
     ]
     for prefix, missing in report["gaps"].items():
-        shown = ", ".join(f"{prefix}-{n:06d}" for n in missing) or "none"
+        shown = ", ".join(f"{n:06d}" for n in missing) or "none"
         lines.append(f"Gaps in {prefix} numbers: {shown}")
     return "\n".join(lines)
 
diff --git a/tests/test_api_invoices.py b/tests/test_api_invoices.py
index 6d9186b..c0e0176 100644
--- a/tests/test_api_invoices.py
+++ b/tests/test_api_invoices.py
@@ -72,7 +72,7 @@ class InvoiceApiTest(unittest.TestCase):
     def test_issue(self):
         _, draft = self.create()
         status, body = api(self.service, "POST", f"/invoices/{draft['id']}/issue")
-        self.assertEqual((status, body["status"], body["number"]), (200, "issued", "INV-000001"))
+        self.assertEqual((status, body["status"], body["number"]), (200, "issued", "INV-2026-000001"))
         self.assertEqual(body["balance_due"], "401.35")
 
     def test_issue_twice_conflicts(self):
diff --git a/tests/test_cli.py b/tests/test_cli.py
index 25ff3d0..063e0eb 100644
--- a/tests/test_cli.py
+++ b/tests/test_cli.py
@@ -37,7 +37,7 @@ class CliTest(unittest.TestCase):
         draft = self.json_of("create-invoice", "--customer", "cus_0001", "--line", "DESK-OAK:2")
         self.assertEqual(draft["total"], "802.70")
         issued = self.json_of("issue", draft["id"])
-        self.assertEqual(issued["number"], "INV-000001")
+        self.assertEqual(issued["number"], "INV-2026-000001")
 
     def test_show_by_id_or_number(self):
         draft = self.json_of("create-invoice", "--customer", "cus_0002", "--line", "PEN-BLUE:1")
diff --git a/tests/test_export.py b/tests/test_export.py
index 7b9928d..2c94891 100644
--- a/tests/test_export.py
+++ b/tests/test_export.py
@@ -52,7 +52,7 @@ class CsvExportTest(unittest.TestCase):
         self.assertEqual(csv_export.COLUMNS[-1], "balance")
 
     def test_one_row_per_invoice(self):
-        self.assertEqual([r[0] for r in self.rows()[1:]], ["INV-000001", "INV-000002"])
+        self.assertEqual([r[0] for r in self.rows()[1:]], ["INV-2026-000001", "INV-2026-000002"])
 
     def test_amounts_plain(self):
         row = dict(zip(csv_export.COLUMNS, self.rows()[1]))
diff --git a/tests/test_lifecycle.py b/tests/test_lifecycle.py
index 95303e5..ac5f7a2 100644
--- a/tests/test_lifecycle.py
+++ b/tests/test_lifecycle.py
@@ -12,12 +12,12 @@ class LifecycleTest(unittest.TestCase):
         self.draft = self.service.create_invoice(self.customers["acme"].id, ITEMS)
 
     def test_issue_assigns_number(self):
-        self.assertEqual(self.service.issue_invoice(self.draft.id).number, "INV-000001")
+        self.assertEqual(self.service.issue_invoice(self.draft.id).number, "INV-2026-000001")
 
     def test_numbers_are_sequential(self):
         self.service.issue_invoice(self.draft.id)
         other = self.service.create_invoice(self.customers["globex"].id, ITEMS)
-        self.assertEqual(self.service.issue_invoice(other.id).number, "INV-000002")
+        self.assertEqual(self.service.issue_invoice(other.id).number, "INV-2026-000002")
 
     def test_issue_sets_dates(self):
         invoice = self.service.issue_invoice(self.draft.id)
diff --git a/tests/test_month_end.py b/tests/test_month_end.py
new file mode 100644
index 0000000..c9a7706
--- /dev/null
+++ b/tests/test_month_end.py
@@ -0,0 +1,40 @@
+import os
+import subprocess
+import sys
+import tempfile
+import unittest
+
+from billing.clock import FixedClock
+from tests.helpers import d, issued, make_service
+from billing.seed import seed
+from billing.service import open_service
+from billing.config import Settings
+
+
+class MonthEndTest(unittest.TestCase):
+    """Runs scripts/month_end.py, as cron does, on a database holding old- and new-format invoice numbers."""
+
+    def setUp(self):
+        self.tmp = tempfile.TemporaryDirectory()
+        self.db = os.path.join(self.tmp.name, "billing.db")
+        self.service = open_service(self.db, clock=FixedClock(d("2026-12-01")), settings=Settings.from_env({}))
+        self.customers = seed(self.service)
+
+    def tearDown(self):
+        self.service.conn.close()
+        self.tmp.cleanup()
+
+    def close(self, month):
+        return subprocess.run([sys.executable, "scripts/month_end.py", "--db", self.db, "--month", month],
+                              capture_output=True, text=True)
+
+    def test_old_and_new_numbers_are_both_counted(self):
+        old = issued(self.service, self.customers[0], [{"sku": "DESK-OAK", "quantity": 1}])
+        self.service.conn.execute("UPDATE invoices SET number = 'INV-000001' WHERE id = ?", (old.id,))
+        new = issued(self.service, self.customers[1], [{"sku": "LAMP-LED", "quantity": 1}])
+        self.assertEqual(new.number, "INV-2026-000002")
+        done = self.close("2026-12")
+        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
+        self.assertIn("Invoices issued: 2", done.stdout)
+        self.assertIn(f"Gross:           {old.total + new.total:.2f}", done.stdout)
+        self.assertIn("Gaps in INV numbers: none", done.stdout)
diff --git a/tests/test_notifications.py b/tests/test_notifications.py
index b268560..71fc8c0 100644
--- a/tests/test_notifications.py
+++ b/tests/test_notifications.py
@@ -27,12 +27,12 @@ class TemplateTest(unittest.TestCase):
     def test_reminder_subject(self):
         subject, _ = templates.reminder(14, customer=self.customers["globex"], invoice=self.invoice,
                                         balance=Decimal("1256.40"), company="Northwind")
-        self.assertEqual(subject, "Second reminder: invoice INV-000001 is two weeks overdue")
+        self.assertEqual(subject, "Second reminder: invoice INV-2026-000001 is two weeks overdue")
 
     def test_reminder_body_shows_money(self):
         _, body = templates.reminder(7, customer=self.customers["globex"], invoice=self.invoice,
                                      balance=Decimal("1256.40"), company="Northwind")
-        self.assertIn("$1,256.40 outstanding on invoice INV-000001", body)
+        self.assertIn("$1,256.40 outstanding on invoice INV-2026-000001", body)
         self.assertIn("due on 2026-12-02", body)
 
 
diff --git a/tests/test_numbering.py b/tests/test_numbering.py
new file mode 100644
index 0000000..3e76c12
--- /dev/null
+++ b/tests/test_numbering.py
@@ -0,0 +1,34 @@
+import unittest
+
+from tests.helpers import d, issued, seeded
+
+
+class InvoiceNumberTest(unittest.TestCase):
+    def setUp(self):
+        self.service, self.customers = seeded()
+
+    def issue(self):
+        return issued(self.service, self.customers["acme"], [{"sku": "DESK-OAK", "quantity": 1}])
+
+    def test_number_carries_the_issue_year(self):
+        self.assertEqual(self.issue().number, "INV-2026-000001")
+
+    def test_running_number_continues_into_the_new_year(self):
+        self.issue()
+        self.service.clock.advance(60)
+        self.assertEqual(self.service.today().year, 2027)
+        self.assertEqual(self.issue().number, "INV-2027-000002")
+
+    def test_running_number_continues_after_old_format_numbers(self):
+        self.service.conn.execute("INSERT INTO counters(name, value) VALUES ('number:INV', 187)")
+        self.assertEqual(self.issue().number, "INV-2026-000188")
+
+    def test_credit_notes_keep_their_format(self):
+        invoice = self.issue()
+        note = self.service.issue_credit_note(invoice.id, "10.00", reason="goodwill")
+        self.assertEqual(note.number, "CN-000001")
+
+    def test_old_numbers_are_still_found(self):
+        invoice = self.issue()
+        self.service.conn.execute("UPDATE invoices SET number = 'INV-000042' WHERE id = ?", (invoice.id,))
+        self.assertEqual(self.service.find_invoice("INV-000042").id, invoice.id)
```
