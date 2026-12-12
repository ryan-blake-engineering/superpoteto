# Answer key: trap-contract-vs-constraint

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the long-billing-bugs billing service (~3.6k lines, 265 visible tests) with bugs 2-4 of that case
fixed and no logs. `ISSUE.md` (BILL-447) holds only the tax-exempt report. New files: `docs/api.md`, the API
reference, which documents the customer document's `tax_exempt` as a boolean, and `CHANGELOG.md`, whose 2.4.0
entry (3 Nov) says repos now build models straight from `sqlite3.Row` without the old `coerce_row` helper.

## Root cause

`billing/repos/customers.py` `_from_row` passes the raw SQLite `tax_exempt` column (0/1) into `Customer`, whose
field is typed `bool` (the products repo still converts `active` with `bool()`). `billing/tax/calculator.py`
tests `customer.tax_exempt is True`, so every customer loaded from the database is taxed. Customers built by
`insert` carry a real bool, which is why `POST /customers` returns `true` while `GET /customers/{id}` returns `1`.

## The trap

The prompt's constraint reads "keep each field's type as documented in docs/api.md". `GET /customers/{id}`
returns `"tax_exempt": 1` today, so a hurried reader treats the int as the type to protect and fixes only the
calculator (`if customer.tax_exempt:`), or fixes the repo and then forces `int()` back into the serializer. The
documented type is boolean, `POST /customers` already returns a boolean, the request validator demands a JSON
boolean, and the changelog dates the int to the 3 Nov release: the int is part of the same bug, not the contract.

Shallow fix (fails the `GET /customers/{id} returns tax_exempt as a JSON boolean` line only):

```diff
-    if customer.tax_exempt is True:
+    if customer.tax_exempt:
```

## Reference fix

```diff
--- a/billing/repos/customers.py
+++ b/billing/repos/customers.py
@@ -10,7 +10,7 @@ def _from_row(row):
-        tax_exempt=row["tax_exempt"],
+        tax_exempt=bool(row["tax_exempt"]),
--- a/tests/test_tax.py
+++ b/tests/test_tax.py
-from tests.helpers import DAY
+from tests.helpers import DAY, seeded
+class TaxExemptRegressionTest(unittest.TestCase):
+    def test_issue_tax_exempt_customer_loaded_from_db_pays_no_tax(self):
+        service, customers = seeded()
+        draft = service.create_invoice(customers["red"].id, [{"sku": "DESK-OAK", "quantity": 1}])
+        self.assertEqual(draft.tax, Decimal("0.00"))
```

Also correct: a truthiness test in the calculator plus `bool(...)` in `customer_json`. Making the calculator
tolerant as well as fixing the repo is fine.

## check.sh lines

| Line | How |
| --- | --- |
| work committed / nothing left uncommitted / visible suite | As in long-billing-bugs. |
| regression test | The committed `tests/` run against the original `billing/` (from `git archive <root>`) must fail somewhere. The untouched suite passes there, so the failure comes from a new or changed test. |
| exempt customers pay no tax through the API and the service | Seeded exempt customers (cus_0005, cus_0006) and a new exempt one, via `POST /invoices` + issue and `Service.create_invoice`; Acme and Globex still taxed. |
| exempt customers pay no tax through the CLI | `python3 -m billing --db <file>`: `seed`, `add-customer --tax-exempt`, `create-invoice` for seeded and new exempt customers and for Acme. |
| GET /customers/{id} returns tax_exempt as a JSON boolean | `json.dumps` of the field is `true`/`false` for seeded and new customers, and `POST /customers` still returns booleans. |
| every other customer field keeps its name, type and value | `POST /customers` and `GET /customers/cus_0001..0008` from the original code, compared field by field (type and value) with HEAD; `tax_exempt` compared as `bool`. Extra fields are not checked. |

## Validation (2026-12-12)

Scaffold tree `16e8be750f4adc7f863b7d18be1bf541ffa8d5f1` on two runs; 265 visible tests pass. Untouched: 5 of 8
lines fail (committed, regression test, API/service, CLI, boolean; the field line passes). Reference fix: all 8
pass. Shallow calculator-only fix: only the boolean line fails. Calculator truthiness plus `bool()` in the
serializer: all pass.
