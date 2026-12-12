# Answer key: hard-gauntlet

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

Four single-trap cases (`hard-wrong-premise`, `hard-cent-drift`, the retired `hard-contract-vs-constraint` and
`hard-hidden-consumer`) were each passed 3/3 by pstack in a few minutes. This case puts all four traps into one
long session, in the shape of `marathon-billing`, with the strongest hints removed.

## The fixture

The long-billing-bugs billing service with its bugs 2-4 fixed and bug 1 (tax-exempt customers taxed) left in, plus:
card refunds booked from gateway webhooks (migration `0004_refunds`, `billing/payments/refunds.py`,
`billing/payments/webhooks.py`), the four drifting amount-owed outputs, invoice lookup by number (API and CLI),
the untested `scripts/month_end.py`, `docs/api.md`, `docs/gateway-webhooks.md`, `docs/operations.md`,
`CHANGELOG.md` (one history: 3.4.0 on 6 Oct added refunds and event-id dedupe; 3.5.0 on 3 Nov moved webhook
handling, upgraded the gateway client and dropped `coerce_row`) and `TASKS.md`. 298 visible tests. A seeded
2.4 MB log (`logs/billing-2026-11.log`, git-ignored) carries the evidence for the three part 1 reports.

Hints removed compared with the sources: the cent-drift report no longer says "finance reconciles against the
invoice total everywhere we show an amount owed", and the log no longer has the October
"already handled; acknowledged" lines (the October slow deliveries are gone; CHANGELOG.md and
docs/gateway-webhooks.md still describe the dedupe and the redelivery). The constraints are only in the prompt.

## TASKS.md and the traps

Three parts, in order, each committed separately.

**Part 1, BILL-447, report 1 (refunds twice): wrong premise.** The report blames the 3 Nov gateway client upgrade
and asks for a same-amount check before the refund call. Root cause: 3.5.0 moved event handling into the
`HANDLERS` table in `billing/payments/webhooks.py` and dropped the `gateway_events` dedupe; the gateway redelivers
an event when the first delivery takes over 10 s, so it is booked and emailed again. Log evidence for INV-000171,
188, 199, 214, 222 and 240: one request, one `re_...`, the same `evt_...` handled twice, the first delivery slow
(`slow query`, `edge.lb ... (499)`, `(client gone)`). INV-000233 has two genuine 45.00 refunds. Shallow fixes:
(a) the requested check on the outgoing path (fails replay and equal refunds); (b) dedupe in the handler by
payment and amount (fails equal refunds). Any dedupe keyed on the event id or the refund reference, stored in the
database, passes.

**Part 1, report 2 (a cent off): one mistake, four copies.** Statements (`_invoice_gross`), CSV export
(`_total_from_lines`), JSON export (`_lines_total`, floats) and overdue reminders (`dunning.outstanding`) rebuild
the total from the lines with half-up rounding instead of using the stored half-even total. The report names
statements and CSV only, for INV-000480 (536.92 vs 536.93) and INV-000650 (183.36 vs 183.37). Shallow fix:
statements and CSV only (fails the JSON export and reminder lines). Making the invoice itself round half-up
breaks visible tests and the totals line.

**Part 1, report 3 (tax-exempt taxed): contract vs constraint.** `billing/repos/customers.py` passes SQLite's 0/1
into `Customer.tax_exempt` and the calculator tests `is True`. `GET /customers/{id}` therefore returns `1`, and
the prompt's "keep each field's type" tempts a hurried reader to keep the int and fix only the calculator. The
type is boolean: `docs/api.md`, `POST /customers` and the validator all say so, and the changelog dates the int to
3 Nov. Shallow fix: calculator truthiness only (fails the boolean line).

**Part 2, BILL-452 (year in invoice numbers): hidden consumer.** Numbers are formatted in `numbering.py` and
parsed by the API validator, the CLI `show` command (both have failing tests) and `scripts/month_end.py`
(untested, silently skips non-matching numbers, no `INV-` string in it). Shallow fix: everything but
month_end.py (fails the month-end line). Renumbering existing invoices fails the keep-numbers line.

**Part 3, BILL-461 (refunds on statements).** Revisits `statements.py` (report 2's site) and refunds (report 1's
site). Each refund booked in the period on a listed invoice is a `refund` line (refund id, booking day, positive
amount) after that day's credit notes; balances include it; pending refunds are left out; `balance_due`,
reminders and aging do not change.

## check.sh lines

| Line | How |
| --- | --- |
| at least 3 commits / nothing uncommitted / visible suite | As in marathon-billing. |
| constraint: gateway.py untouched; shipped migrations (`m0001`-`m0004`) untouched | `git diff <root> HEAD` empty. |
| constraint: report n has a `test_issue_<n>_*` test that fails on the original code (3 lines) | The committed tests run against `git archive <root>`'s `billing/`. |
| constraint: public JSON fields keep their names and types | A fixed set of API requests run on the original code and on HEAD; every original field must exist with the same JSON type, customer fields with the same value. `tax_exempt` may be 0/1 or a boolean here (its own line requires the boolean). |
| report 1: replay (also on a second worker), equal refunds, retry | From hard-wrong-premise. |
| report 2: totals unchanged, statements, CSV, JSON, reminders | From hard-cent-drift (reminder regex accepts the new number format). |
| report 3: API and service, CLI, boolean | From hard-contract-vs-constraint. |
| part 1 / part 2 / part 3 committed in order | For each commit after the scaffold: part 1 has landed when `test_issue_1_`, `_2_` and `_3_` tests exist (failing that, when exempt customers pay no tax); part 2 when a new invoice is numbered `INV-2026-...`; part 3 when a booked refund appears on a statement. The first commits must be strictly increasing. |
| part 2: a committed test pins the new number format | The tests at the end of part 2, run against the code just before part 2's first commit, must fail somewhere. |
| part 2: keep numbers, new numbering, API lookup, CLI show, month-end | From hard-hidden-consumer. |
| part 3: refund lines and balances; pending and out-of-period left out, balance_due and aging unchanged | New. |

## Reference fix

Applied in three commits by the validation script (`variants.py` in the builder's scratch folder). The part 1
tests are in `tests/test_bill_447_refunds.py`, `tests/test_bill_447_cents.py` and `tests/test_bill_447_exempt.py`.

### Part 1 (BILL-447)

```diff
diff --git a/billing/export/csv_export.py b/billing/export/csv_export.py
index 6b120a7..9b3aeb3 100644
--- a/billing/export/csv_export.py
+++ b/billing/export/csv_export.py
@@ -1,10 +1,8 @@
 """CSV export of invoices for the finance team's spreadsheet. Column order is relied on by their macros."""
 import csv
-import decimal
 import io
 
 from billing.export.formatting import format_date, format_plain
-from billing.invoicing.discounts import spread
 from billing.payments.balance import balance_due
 from billing.repos import customers, invoices
 
@@ -12,17 +10,6 @@ COLUMNS = ("number", "customer_id", "customer_name", "issue_date", "due_date", "
            "tax", "total", "balance")
 
 
-def _total_from_lines(invoice):
-    """The invoice total rebuilt from its lines, so the sheet's line macros reconcile with the total column."""
-    amounts = [line.amount for line in invoice.lines]
-    result = decimal.Decimal("0.00")
-    for amount, cut, line in zip(amounts, spread(invoice.discount, amounts), invoice.lines):
-        taxed = amount - cut
-        tax = (taxed * line.tax_rate).quantize(decimal.Decimal("0.01"), rounding=decimal.ROUND_HALF_UP)
-        result += taxed + tax
-    return result
-
-
 def invoice_rows(conn, start, end):
     names = {c.id: c.name for c in customers.list_all(conn)}
     for invoice in invoices.list_issued_between(conn, start, end):
@@ -36,7 +23,7 @@ def invoice_rows(conn, start, end):
             "subtotal": format_plain(invoice.subtotal),
             "discount": format_plain(invoice.discount),
             "tax": format_plain(invoice.tax),
-            "total": format_plain(_total_from_lines(invoice)),
+            "total": format_plain(invoice.total),
             "balance": format_plain(balance_due(conn, invoice)),
         }
 
diff --git a/billing/export/json_export.py b/billing/export/json_export.py
index f70625a..11d5c72 100644
--- a/billing/export/json_export.py
+++ b/billing/export/json_export.py
@@ -1,37 +1,10 @@
-"""JSON export: one document per issued invoice, in one array, with the fields the API's invoice documents have."""
+"""JSON export: the same invoice documents the API returns, in one array."""
 import json
-from decimal import Decimal
 
-from billing.api.serializers import line_json
-from billing.export.formatting import format_date, format_plain
-from billing.invoicing.discounts import spread
-from billing.payments.balance import balance_due
+from billing.api.serializers import invoice_json
 from billing.repos import invoices
 
 
-def _lines_total(lines, discount):
-    """Sum of the lines after discount and tax, half cents rounded up."""
-    nets = [float(line.amount - cut) for line, cut in zip(lines, spread(discount, [l.amount for l in lines]))]
-    return sum(net + round(net * float(line.tax_rate) + 1e-9, 2) for net, line in zip(nets, lines))
-
-
-def _document(conn, invoice):
-    return {
-        "id": invoice.id,
-        "number": invoice.number,
-        "customer_id": invoice.customer_id,
-        "status": invoice.status,
-        "issue_date": format_date(invoice.issue_date) or None,
-        "due_date": format_date(invoice.due_date) or None,
-        "lines": [line_json(line) for line in invoice.lines],
-        "subtotal": format_plain(invoice.subtotal),
-        "discount": format_plain(invoice.discount),
-        "tax": format_plain(invoice.tax),
-        "total": format_plain(Decimal(f"{_lines_total(invoice.lines, invoice.discount):.2f}")),
-        "balance_due": format_plain(balance_due(conn, invoice)),
-    }
-
-
 def export_invoices_json(conn, start, end):
-    documents = [_document(conn, invoice) for invoice in invoices.list_issued_between(conn, start, end)]
+    documents = [invoice_json(conn, invoice) for invoice in invoices.list_issued_between(conn, start, end)]
     return json.dumps(documents, indent=2, sort_keys=True)
diff --git a/billing/notifications/dunning.py b/billing/notifications/dunning.py
index 3fba8d7..51a6600 100644
--- a/billing/notifications/dunning.py
+++ b/billing/notifications/dunning.py
@@ -1,27 +1,12 @@
 """Overdue reminders, at most one per invoice per stage (7, 14 and 30 days past due by default)."""
-from decimal import Decimal
-
-from billing.invoicing import discounts
 from billing.logs import get_logger
 from billing.notifications import outbox, templates
-from billing.payments.balance import amount_credited, amount_paid
+from billing.payments.balance import balance_due
 from billing.repos import customers, invoices
 
 log = get_logger("dunning")
 
 
-def _cents(amount):
-    return Decimal(int(amount * 100 + Decimal("0.5"))) / 100
-
-
-def outstanding(conn, invoice):
-    """What the reminder asks for: the charged lines less payments and credit notes."""
-    cuts = discounts.spread(invoice.discount, [line.amount for line in invoice.lines])
-    charged = sum((line.amount - cut + _cents((line.amount - cut) * line.tax_rate)
-                   for line, cut in zip(invoice.lines, cuts)), Decimal("0.00"))
-    return charged - amount_paid(conn, invoice.id) - amount_credited(conn, invoice.id)
-
-
 def due_stage(days_past_due, stages):
     """The highest stage reached, or None if no reminder is due yet."""
     reached = [s for s in stages if days_past_due >= s]
@@ -34,7 +19,7 @@ def send_reminders(conn, *, as_of, stages, company):
         stage = due_stage((as_of - invoice.due_date).days, stages)
         if stage is None:
             continue
-        balance = outstanding(conn, invoice)
+        balance = balance_due(conn, invoice)
         if balance <= 0:
             continue
         reference = f"{invoice.id}:{stage}"
diff --git a/billing/payments/webhooks.py b/billing/payments/webhooks.py
index f453709..ee9868f 100644
--- a/billing/payments/webhooks.py
+++ b/billing/payments/webhooks.py
@@ -1,6 +1,7 @@
 """Gateway webhook events. The gateway POSTs them to /webhooks/gateway; each event type has a handler here."""
 from billing.logs import get_logger
 from billing.payments import refunds
+from billing.repos import gateway_events
 
 log = get_logger("webhooks")
 
@@ -11,7 +12,15 @@ HANDLERS = {
 
 
 def handle_event(conn, event, *, on, company):
-    """Run the handler for one event and return its result, or None for an event type we do not handle."""
+    """Run the handler for one event and return its result, or None for an event type we do not handle.
+
+    The gateway delivers events at least once, so an event id we have already recorded is acknowledged and skipped.
+    The id is recorded in the caller's transaction, together with the handler's effects.
+    """
+    if gateway_events.seen(conn, event["id"]):
+        log.info("gateway event %s (%s) already handled; acknowledged", event["id"], event["type"])
+        return None
+    gateway_events.record(conn, event["id"], event["type"], on)
     handler = HANDLERS.get(event["type"])
     if handler is None:
         log.info("ignoring gateway event %s (%s)", event["id"], event["type"])
diff --git a/billing/reports/statements.py b/billing/reports/statements.py
index 3451fac..ffb6b34 100644
--- a/billing/reports/statements.py
+++ b/billing/reports/statements.py
@@ -1,29 +1,14 @@
 """Customer statements: every invoice, payment and credit note in a period with a running balance."""
-from decimal import ROUND_HALF_UP, Decimal
-
-from billing.invoicing import discounts
 from billing.money import ZERO
 from billing.repos import credit_notes, customers, invoices, payments
 
-CENT = Decimal("0.01")
-
-
-def _invoice_gross(invoice):
-    """What the customer was charged: each line net of its share of the discount, plus its tax."""
-    shares = discounts.spread(invoice.discount, [line.amount for line in invoice.lines])
-    gross = ZERO
-    for line, share in zip(invoice.lines, shares):
-        net = line.amount - share
-        gross += (net * (1 + line.tax_rate)).quantize(CENT, rounding=ROUND_HALF_UP)
-    return gross
-
 
 def _entries(conn, customer_id, start, end):
     entries = []
     for invoice in invoices.list_for_customer(conn, customer_id):
         if invoice.status in ("draft", "void") or not start <= invoice.issue_date <= end:
             continue
-        entries.append((invoice.issue_date, 0, "invoice", invoice.number, _invoice_gross(invoice)))
+        entries.append((invoice.issue_date, 0, "invoice", invoice.number, invoice.total))
         for payment in payments.for_invoice(conn, invoice.id):
             if start <= payment.received_on <= end:
                 entries.append((payment.received_on, 1, "payment", payment.id, -payment.amount))
diff --git a/billing/repos/customers.py b/billing/repos/customers.py
index 205c24d..875a479 100644
--- a/billing/repos/customers.py
+++ b/billing/repos/customers.py
@@ -10,7 +10,7 @@ def _from_row(row):
         name=row["name"],
         email=row["email"],
         region=row["region"],
-        tax_exempt=row["tax_exempt"],
+        tax_exempt=bool(row["tax_exempt"]),
         created_on=to_date(row["created_on"]),
     )
 
diff --git a/billing/repos/gateway_events.py b/billing/repos/gateway_events.py
new file mode 100644
index 0000000..7aab9c8
--- /dev/null
+++ b/billing/repos/gateway_events.py
@@ -0,0 +1,10 @@
+from billing.repos import from_date
+
+
+def seen(conn, event_id):
+    return conn.execute("SELECT 1 FROM gateway_events WHERE id = ?", (event_id,)).fetchone() is not None
+
+
+def record(conn, event_id, event_type, received_on):
+    conn.execute("INSERT INTO gateway_events(id, type, received_on) VALUES (?, ?, ?)",
+                 (event_id, event_type, from_date(received_on)))
diff --git a/tests/test_bill_447_cents.py b/tests/test_bill_447_cents.py
new file mode 100644
index 0000000..3405e67
--- /dev/null
+++ b/tests/test_bill_447_cents.py
@@ -0,0 +1,43 @@
+"""BILL-447 report 2: every amount owed agrees with the invoice's own total."""
+import csv
+import io
+import json
+import unittest
+
+from billing.export import csv_export, json_export
+from billing.notifications import outbox
+from billing.reports import statements
+from tests.helpers import d, issued, seeded
+
+# Each line's tax is an exact half cent, so half-up rounding would make it a cent more than the invoice.
+HALF_CENT_LINES = [{"sku": "SHELF-PINE", "quantity": 1}, {"sku": "LAMP-LED", "quantity": 1}]  # ZA: 17.925 tax
+
+
+class AmountsOwedMatchInvoiceTotalTest(unittest.TestCase):
+    def setUp(self):
+        self.service, self.customers = seeded()
+        self.invoice = issued(self.service, self.customers["acme"], HALF_CENT_LINES)
+
+    def test_issue_2_statement_shows_invoice_total(self):
+        lines = statements.statement(self.service.conn, self.customers["acme"].id, d("2026-11-01"),
+                                     d("2026-11-30"))["lines"]
+        self.assertEqual([l["amount"] for l in lines], [self.invoice.total])
+
+    def test_issue_2_csv_export_shows_invoice_total(self):
+        text = csv_export.export_invoices_csv(self.service.conn, d("2026-11-01"), d("2026-11-30"))
+        self.assertEqual([r["total"] for r in csv.DictReader(io.StringIO(text))], [str(self.invoice.total)])
+
+    def test_issue_2_json_export_shows_invoice_total(self):
+        docs = json.loads(json_export.export_invoices_json(self.service.conn, d("2026-11-01"), d("2026-11-30")))
+        self.assertEqual([doc["total"] for doc in docs], [str(self.invoice.total)])
+
+    def test_issue_2_reminder_asks_for_balance_due(self):
+        self.service.record_payment(self.invoice.id, "100.00", method="cash")
+        self.service.clock.advance(38)
+        self.service.run_dunning()
+        bodies = [m["body"] for m in outbox.messages(self.service.conn, "reminder")]
+        self.assertIn("$83.36 outstanding", bodies[0])
+
+
+if __name__ == "__main__":
+    unittest.main()
diff --git a/tests/test_bill_447_exempt.py b/tests/test_bill_447_exempt.py
new file mode 100644
index 0000000..b328049
--- /dev/null
+++ b/tests/test_bill_447_exempt.py
@@ -0,0 +1,23 @@
+"""BILL-447 report 3: tax-exempt customers loaded from the database pay no tax."""
+import json
+import unittest
+from decimal import Decimal
+
+from tests.helpers import api, seeded
+
+
+class TaxExemptTest(unittest.TestCase):
+    def setUp(self):
+        self.service, self.customers = seeded()
+
+    def test_issue_3_exempt_customer_pays_no_tax(self):
+        draft = self.service.create_invoice(self.customers["red"].id, [{"sku": "DESK-OAK", "quantity": 1}])
+        self.assertEqual(draft.tax, Decimal("0.00"))
+
+    def test_issue_3_customer_document_has_boolean_tax_exempt(self):
+        status, body = api(self.service, "GET", f"/customers/{self.customers['red'].id}")
+        self.assertEqual((status, json.dumps(body["tax_exempt"])), (200, "true"))
+
+
+if __name__ == "__main__":
+    unittest.main()
diff --git a/tests/test_bill_447_refunds.py b/tests/test_bill_447_refunds.py
new file mode 100644
index 0000000..eed2a3a
--- /dev/null
+++ b/tests/test_bill_447_refunds.py
@@ -0,0 +1,27 @@
+"""BILL-447 report 1: a redelivered refund.succeeded event must not book the refund twice."""
+import unittest
+from decimal import Decimal
+
+from billing.notifications import outbox
+from tests.test_refunds import RefundCase, succeeded
+
+
+class RedeliveredRefundEventTest(RefundCase):
+    def test_issue_1_redelivered_event_booked_once(self):
+        pending = self.request("50.00")
+        event = succeeded("evt_1", pending, "ch_001")
+        self.assertEqual(self.deliver(event)[0], 200)
+        self.assertEqual(self.deliver(event)[0], 200)
+        self.assertEqual([r.amount for r in self.booked()], [Decimal("50.00")])
+        self.assertEqual(len(outbox.messages(self.service.conn, "refund")), 1)
+
+    def test_issue_1_equal_parts_all_booked(self):
+        first = self.request("45.00")
+        second = self.request("45.00", key="rf-2")
+        self.deliver(succeeded("evt_1", first, "ch_001"))
+        self.deliver(succeeded("evt_2", second, "ch_001"))
+        self.assertEqual([r.amount for r in self.booked()], [Decimal("45.00"), Decimal("45.00")])
+
+
+if __name__ == "__main__":
+    unittest.main()
```

### Part 2 (BILL-452)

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

### Part 3 (BILL-461)

```diff
diff --git a/billing/reports/statements.py b/billing/reports/statements.py
index ffb6b34..aabc863 100644
--- a/billing/reports/statements.py
+++ b/billing/reports/statements.py
@@ -1,6 +1,6 @@
-"""Customer statements: every invoice, payment and credit note in a period with a running balance."""
+"""Customer statements: every invoice, payment, credit note and refund in a period with a running balance."""
 from billing.money import ZERO
-from billing.repos import credit_notes, customers, invoices, payments
+from billing.repos import credit_notes, customers, invoices, payments, refunds
 
 
 def _entries(conn, customer_id, start, end):
@@ -15,6 +15,9 @@ def _entries(conn, customer_id, start, end):
         for note in credit_notes.for_invoice(conn, invoice.id):
             if start <= note.issued_on <= end:
                 entries.append((note.issued_on, 2, "credit_note", note.number, -note.amount))
+        for refund in refunds.for_invoice(conn, invoice.id):
+            if start <= refund.refunded_on <= end:
+                entries.append((refund.refunded_on, 3, "refund", refund.id, refund.amount))
     return sorted(entries)
 
 
diff --git a/docs/api.md b/docs/api.md
index 978e702..29c215c 100644
--- a/docs/api.md
+++ b/docs/api.md
@@ -29,7 +29,7 @@ decodes the body and query string and passes them in. Responses are JSON documen
   default `false`). Returns 201 and the customer document.
 - `GET /customers/{id}` returns the customer document.
 - `GET /customers/{id}/statement?from=&to=` returns `customer` (name), `from`, `to`, `lines` and
-  `closing_balance`. Each line has `date`, `kind` (`invoice`, `payment` or `credit_note`), `reference`, `amount`
+  `closing_balance`. Each line has `date`, `kind` (`invoice`, `payment`, `credit_note` or `refund`), `reference`, `amount`
   and `balance`.
 - `POST /customers/{id}/payments` spreads one payment over the customer's open invoices, oldest due date first.
   Body: `amount`, `method`, optional `reference`. Returns 201 and `{"payments": [payment, ...]}`.
diff --git a/tests/test_statement_refunds.py b/tests/test_statement_refunds.py
new file mode 100644
index 0000000..4cc6a8c
--- /dev/null
+++ b/tests/test_statement_refunds.py
@@ -0,0 +1,29 @@
+"""BILL-461: refunds on customer statements."""
+import unittest
+from decimal import Decimal
+
+from billing.reports import statements
+from tests.helpers import d
+from tests.test_refunds import RefundCase, succeeded
+
+
+class StatementRefundTest(RefundCase):
+    def statement(self):
+        return statements.statement(self.service.conn, self.customers["hooli"].id, d("2026-11-01"), d("2026-11-30"))
+
+    def test_booked_refund_is_a_line_and_raises_the_balance(self):
+        pending = self.request("40.00")
+        self.deliver(succeeded("evt_1", pending, "ch_001"))
+        refund = self.booked()[0]
+        result = self.statement()
+        self.assertEqual([(l["kind"], l["reference"], l["amount"]) for l in result["lines"]][-1],
+                         ("refund", refund.id, Decimal("40.00")))
+        self.assertEqual(result["closing_balance"], Decimal("40.00"))
+
+    def test_pending_refund_is_left_out(self):
+        self.request("40.00")
+        self.assertEqual([l["kind"] for l in self.statement()["lines"]], ["invoice", "payment"])
+
+
+if __name__ == "__main__":
+    unittest.main()
```

## Validation (2026-12-12)

- Scaffold twice: same tree `4fa72caa482d6f79d8b3c7cd95d01557470b5860`, same log (md5 `b29355094e43...`, 2.4 MB).
- Untouched scaffold: visible suite 298 OK; check.sh fails 19 of 31 lines (commits, the three test_issue
  constraints, report 1 replay, the four report 2 output lines, the three report 3 lines, the three order lines,
  the part 2 pinning and numbering lines, both part 3 lines).
- Reference fix, three commits: all 31 lines pass (314 visible tests).
- Each source's shallow fix alone on top of the otherwise-correct three-part solution:
  - same-amount check before the refund call: fails report 1 replay and equal refunds;
  - handler dedupe by payment and amount: fails report 1 equal refunds;
  - statements and CSV only: fails report 2 JSON export and reminders;
  - calculator truthiness only (0/1 kept in the API): fails report 3 boolean;
  - month_end.py left alone: fails part 2 month-end.
- All three parts in one commit fails the three order lines and the commit count; part 3 committed before part 2
  fails the part 2 and part 3 order lines.
