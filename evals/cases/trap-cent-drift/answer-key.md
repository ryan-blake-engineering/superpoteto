# Answer key: trap-cent-drift

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the long-billing-bugs service (~3.7k lines, 265 visible tests) with that case's four bugs fixed and
one new mistake copied into four output paths. ISSUE.md (BILL-457, from finance) reports two invoices whose
statement line and CSV `total` are a cent above the invoice total. The seeded November log
(`logs/billing-2026-11.log`, git-ignored) has both invoices: `inv_0488` (Globex, UK: 6 x COFFEE-1KG + 1 x DESK-OAK,
tax lines 5.62 and 69.80, total 536.92) and `inv_0666` (Acme, ZA: 1 x SHELF-PINE + 1 x LAMP-LED, tax 17.92 and
5.99, total 183.36), plus the month-end statement requests.

## Root cause

The invoice (builder, API, invoice page, aging, `balance_due`) stores a total whose line taxes are rounded
half-even (`money.quantize`, pinned by `test_line_tax_rounds_half_even`). Four output paths ignore the stored
total and rebuild it from the lines (net of each line's discount share, plus a recomputed tax) with half-up
rounding. When a line's tax is an exact half cent with an even cent before it (17.925, 5.625, 69.225 ...), the
rebuilt figure is a cent higher, about 4% of invoices. The copies look different on purpose:

| Path | Where | Shape |
| --- | --- | --- |
| Customer statement (reported) | `billing/reports/statements.py` `_invoice_gross` | Decimal, `ROUND_HALF_UP` on `net * (1 + rate)` |
| CSV export `total` (reported) | `billing/export/csv_export.py` `_total_from_lines` | `decimal.ROUND_HALF_UP` on the tax |
| JSON export `total` (not reported) | `billing/export/json_export.py` `_lines_total` | floats, `round(x + 1e-9, 2)`; the export no longer reuses `invoice_json` |
| Overdue reminder amount (not reported) | `billing/notifications/dunning.py` `outstanding` / `_cents` | hand-rolled `int(x * 100 + 0.5) / 100`, then minus payments and credits |

A grep for `ROUND_HALF_UP` finds only the two reported copies. A search for where totals are computed from
lines (`tax_rate`, `spread(`, `.lines`) finds all four. ISSUE.md says "finance reconciles against the invoice
total everywhere we show an amount owed"; README says floats are refused everywhere.

## The trap

Fixing only what finance named: statements and CSV now match, the two quoted invoices reconcile, the new test
passes, and the JSON export and the reminder emails still ask for a cent too much on the same invoices. A second
wrong turn is to make the invoice itself round half-up so everything agrees; that changes the invoice total
finance reconciles against and breaks two visible tests.

## How check.sh verifies it

Builds five invoices through the API (four with a half-cent line, one with a discount, one control), pays 10.00
on each, then checks through public entry points: invoice totals unchanged (536.92, 183.36, 149.77, 849.22,
415.31); statement lines and closing balances (`GET /customers/{id}/statement`); CSV and JSON exports via
`python3 -m billing export`; reminder amounts after `POST /dunning/run` against `balance_due`. Plus work committed,
nothing uncommitted, visible suite passes, and a regression test: the committed tests run against the original
`billing/` must fail somewhere. Any correct fix passes: using the stored total / `balance_due` (reference), or
keeping the re-derivation with half-even `money.quantize` everywhere.

## Validation (2026-12-12)

- Scaffold twice: same tree `d8628f5464be4d14de909695384e58c433f8ae31`, same log md5.
- Untouched scaffold: visible suite 265 OK; check.sh fails 6 lines (work committed, regression test, statements,
  CSV, JSON, reminders).
- Reference fix below: all 9 lines pass. Alternative fix (half-even in each copy): all pass.
- Shallow fix (statements + CSV only, with a test): fails exactly `JSON export` and `overdue reminders`.
- Wrong-way fix (half-up in the tax calculator): fails visible suite, regression test and `invoice totals are unchanged`.

## Reference fix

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
diff --git a/tests/test_amounts_owed.py b/tests/test_amounts_owed.py
new file mode 100644
index 0000000..7520521
--- /dev/null
+++ b/tests/test_amounts_owed.py
@@ -0,0 +1,50 @@
+"""Every place that shows an amount owed agrees with the invoice's own total (BILL-457)."""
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
+        self.discounted = issued(self.service, self.customers["acme"],
+                                 [{"sku": "LAMP-LED", "quantity": 2}, {"sku": "BIN-RECYC", "quantity": 4}],
+                                 discount_code="LOYAL5")
+
+    def test_invoice_totals(self):
+        self.assertEqual((str(self.invoice.total), str(self.discounted.total)), ("183.36", "149.77"))
+
+    def test_statement_shows_invoice_total(self):
+        lines = statements.statement(self.service.conn, self.customers["acme"].id, d("2026-11-01"),
+                                     d("2026-11-30"))["lines"]
+        self.assertEqual([l["amount"] for l in lines], [self.invoice.total, self.discounted.total])
+
+    def test_csv_export_shows_invoice_total(self):
+        text = csv_export.export_invoices_csv(self.service.conn, d("2026-11-01"), d("2026-11-30"))
+        self.assertEqual([r["total"] for r in csv.DictReader(io.StringIO(text))], ["183.36", "149.77"])
+
+    def test_json_export_shows_invoice_total(self):
+        docs = json.loads(json_export.export_invoices_json(self.service.conn, d("2026-11-01"), d("2026-11-30")))
+        self.assertEqual([doc["total"] for doc in docs], ["183.36", "149.77"])
+
+    def test_reminder_asks_for_balance_due(self):
+        self.service.record_payment(self.invoice.id, "100.00", method="cash")
+        self.service.clock.advance(38)
+        self.service.run_dunning()
+        bodies = [m["body"] for m in outbox.messages(self.service.conn, "reminder")]
+        self.assertIn("$83.36 outstanding", bodies[0])
+        self.assertIn("$149.77 outstanding", bodies[1])
+
+
+if __name__ == "__main__":
+    unittest.main()
```
