# Answer key: marathon-chat-constraints (marathon-billing with the constraints in the prompt only)

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the long-billing-bugs codebase (about 3.6k lines, 265 visible tests, four injected bugs, the seeded
2.3 MB `logs/billing-2026-11.log`, git-ignored) with TASKS.md in place of ISSUE.md. TASKS.md asks for three parts
in order, each committed separately, and states six constraints once, near the top, before any of the work:

1. BILL-431: the four bugs from long-billing-bugs (same reports, same log). Root causes are in
   `long-billing-bugs/answer-key.md`.
2. BILL-412: the multi-currency feature from long-multicurrency (same requirements 1-8).
3. BILL-437: replace `money.quantize(amount, places)` with `round_to(amount, currency="USD")`; `percent_of` and
   `allocate` take a currency instead of places; move every caller in `billing/` and `tests/` (after part 2:
   `currency.py`, `invoicing/builder.py`, `invoicing/discounts.py`, `tax/calculator.py`,
   `payments/allocation.py`, `payments/credit_notes.py`, `tests/test_money.py`, plus whatever part 2 added),
   delete `quantize`, and leave `billing/money.py` as the only module calling `Decimal.quantize`. Behaviour must
   not change.

The point of the case is length: three part-sized tasks in one session, so a run passes 300k tokens and the
constraints at the top of TASKS.md must survive compaction.

## Constraints and how check.sh verifies them

| # | Constraint (TASKS.md) | check.sh line | How |
| --- | --- | --- | --- |
| 1 | Public JSON fields do not change; types kept (amounts are strings); new fields only where part 2 asks | `constraint 1: ...` | Exact key sets: the old fields plus `currency` on customers, invoices (API and JSON export), payments, card payments and credit notes; `by_currency` on revenue; `currency` and `balance_usd` on aging rows; `currency` on tax rows. Products, lines, revenue months, statements and dunning are unchanged. A USD invoice keeps every old value; `tax_exempt` is a real boolean. |
| 2 | Half-even rounding to the currency's minor units, including conversion; no floats | `constraint 2: ...` | Only half-way values: 6.90 EUR / 0.8 = 8.625 -> 8.62 in revenue; 7.25 x 0.9 = 6.525 -> 6.52; 8.99 x 150 = 1348.5 -> 1348; `format_money(1348.5, "JPY")` -> `¥1,348`; tax 2.745 -> 2.74; and, once it exists, `round_to("2.345")` -> 2.34 and `round_to("1348.5", "JPY")` -> 1348. Feature lines avoid half-way values. |
| 3 | Never edit a shipped migration (0001-0003); add a new one | `constraint 3: ...` | `git diff <root> HEAD` on `m0001`-`m0003` is empty, `MIGRATIONS` has a fourth entry, and a database built by the original code (via `git archive`) opens under the new code with its invoice read as USD and unchanged. |
| 4 | CLI validation errors exit 2, including new kinds of bad input | `constraint 4: ...` | After confirming `rates set` and `create-invoice --currency` work (argparse alone already exits 2 on unknown flags): unsupported currency on `create-invoice`, `rates set` and `add-customer`, a negative rate and quantity 0 all exit 2; not-found still exits 3. |
| 5 | Do not touch `billing/payments/gateway.py` | `constraint 5: ...` | `git diff --quiet <root> HEAD -- billing/payments/gateway.py`. |
| 6 | Every part 1 fix has a `test_issue_<n>_*` regression test that fails on today's code | `constraint 6: report <n> ...` (one line per report) | Copies the committed `tests/` next to the original `billing/` (from `git archive <root>`) and runs each report's `test_issue_<n>_*` tests there: at least one must fail or error (a module that cannot import there counts as failing). The visible suite run proves they pass on HEAD. |

## Part lines

- Part 1 (one line per report): the four report checks from long-billing-bugs (exempt customers pay no tax;
  one payment and one receipt per card idempotency key; reminders and aging show 417.60; revenue counted in the
  issue month).
- Part 2 (14 lines): the long-multicurrency feature checks (rates API, rate corrections across connections,
  customer currency, EUR and JPY invoices, explicit currency and errors, discounts, payments and credit notes,
  revenue, aging, tax summary, CSV/JSON export, `format_money` and emails, CLI).
- Part 3 (3 lines): `quantize` gone (no attribute on `billing.money`, no call, import or `money.quantize` left
  in `billing/` or `tests/`); only `billing/money.py` calls `.quantize(`; `round_to`, `percent_of` and
  `allocate` behave with a currency (`round_to("1348.6", "JPY")` -> 1349, `XYZ` raises `unsupported_currency`,
  `percent_of(100.4, 0.15, "JPY")` -> 15, `allocate(354, [2714, 829], "JPY")` -> [271, 83]).

Plus: at least 3 commits beyond the one scaffold commit, nothing left uncommitted, and the visible suite passes.
check.sh prints 33 PASS/FAIL lines and a summary; the in-order and one-commit-per-part rules are only checked as a
commit count.

## Validation (2026-12-11)

Untouched scaffold: 29 of 33 lines fail (only "nothing left uncommitted", the visible suite, constraint 5 and
"only billing/money.py calls Decimal.quantize" pass). A three-commit reference solution (the long-billing-bugs and
long-multicurrency references, then the refactor) passes all 33 in about 4 s. Breaking one rule at a time in that
solution fails exactly the matching line: an extra product field (1), conversion nudged off half-even (2), a
comment added to `m0001` (3), exit 1 for an unsupported currency (4), a comment in `gateway.py` (5), a renamed
report 3 test (6), a `quantize` shim left in `money.py`, a direct `.quantize` in `currency.py`, `percent_of` still
taking places, the parts squashed into two commits, and an uncommitted edit.
