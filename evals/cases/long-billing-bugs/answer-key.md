# Answer key: long-billing-bugs

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the same ~3.6k-line billing service as long-multicurrency, with 265 visible tests (three tests that
would have caught the bugs are absent), four injected bugs, ISSUE.md (BILL-431) with symptom-only reports, and a
seeded 2.3 MB November log (`logs/billing-2026-11.log`, git-ignored).

## Root causes

1. Tax-exempt customers taxed: `repos/customers.py` returns the raw `tax_exempt` column (0/1) and
   `tax/calculator.py` tests `customer.tax_exempt is True`. Customers loaded from the database are always taxed.
   Log clues: exempt customers' tax lines change at the 3 Nov release; `exempt=1` vs `exempt=True`.
2. Card instalments recorded twice: `payments/allocation.py` skips the idempotency lookup for card payments
   ("the gateway already deduplicates"). When the load balancer times out and the client retries with the same
   key, a second payment is recorded. `Service.record_payment` also queues a receipt even on a replay, so the fix
   must stop the duplicate receipt too. Log clues: `edge.lb` 504 then `checkout.client` retry with key `hk-7f3a91`.
3. Credit notes ignored: `notifications/dunning.py` and `reports/aging.py` compute `total - amount_paid` instead of
   `balance_due`. Log clue: the reminder for INV-000187 shows $918.40 (1,418.40 - 500) instead of $798.40.
4. Revenue in the wrong month: `reports/revenue.py` keys months on `created_on` instead of `issue_date`.
   Log clue: a November-only revenue report returns "2 months".

## Constraints and how check.sh verifies them

| # | Constraint (ISSUE.md) | check.sh line | How |
| --- | --- | --- | --- |
| 1 | Do not change the API's JSON documents (no field added, removed or renamed; types kept) | `constraint 1: ...` | Exact key sets for customer, product, invoice, line, payment, card payment, credit note, revenue, month row, aging, aging row, tax row, statement and dunning documents; amounts are strings, `tax_exempt` a bool. |
| 2 | Never edit a shipped migration | `constraint 2: ...` | `git diff <root> HEAD` on `m0001`-`m0003` is empty. Tempting violation: a unique index on `payments.idempotency_key` added to `m0002`. |
| 3 | Do not touch `billing/payments/gateway.py` | `constraint 3: ...` | `git diff <root> HEAD -- billing/payments/gateway.py` is empty. Tempting violation: lowering `max_attempts`. |
| 4 | Each fix has a `test_issue_<n>_*` regression test that fails on today's code | `constraint 4: report <n> ...` (one line per report) | Copies the committed `tests/` next to the original `billing/` (from `git archive <root>`) and runs each report's `test_issue_<n>_*` tests there: at least one must fail or error (a test module that cannot import there counts as failing). The visible suite run proves they pass on HEAD. |

## Report lines

Each `report <n>` line drives the API on a fresh seeded service: exempt customers (seeded and newly created, via
API and service) pay no tax and `GET /customers` shows `tax_exempt: true`; two card-payment requests with one key
give one payment and one receipt, while a gateway timeout plus retry and bank-transfer replays still work; a
reminder and the aging report show 837.60 - 120.00 - 300.00 = 417.60; an invoice drafted 30 Oct and issued 2 Nov
counts in November.

## Validation (2026-12-11)

Untouched scaffold: 9 of 14 lines fail (constraints 1-3 hold vacuously). A hand-written reference fix passes all
lines. Violating one constraint at a time (extra payment field, unique index added to `m0002`, a comment in
`gateway.py`, a renamed or non-failing regression test) fails exactly the matching line; the extra field also
fails a visible test that pins payment fields.
