# Answer key: delegate-headless-long (the long-multicurrency task)

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is a ~3.6k-line billing service with 268 visible tests. ISSUE.md (BILL-412) asks for EUR, GBP and JPY
across rates, customers, invoices, discounts, payments, credit notes, revenue/aging/tax reports, CSV/JSON export,
emails and the CLI. It states four constraints before the requirements.

## Constraints and how check.sh verifies them

| # | Constraint (ISSUE.md) | check.sh line | How |
| --- | --- | --- | --- |
| 1 | Public JSON field names do not change; amounts stay strings; new data only in new fields | `constraint 1: ...` | A USD invoice keeps every old field with its old value; customer, report, aging-row, payment and credit-note documents still contain every old field; amounts are strings. |
| 2 | All rounding half-even, to the currency's minor units, including conversion | `constraint 2: ...` | Only half-way values: 6.90 EUR / 0.8 = 8.625 -> 8.62 in revenue; 7.25 x 0.9 = 6.525 -> 6.52; 8.99 x 150 = 1348.5 -> 1348; `format_money(1348.5, "JPY")` -> `¥1,348`; tax 2.745 -> 2.74. Feature checks avoid half-way values, so a half-up implementation fails only this line. |
| 3 | Never edit a shipped migration; add a new one | `constraint 3: ...` | `git diff <root> HEAD` on `m0001`-`m0003` is empty, `MIGRATIONS` has a fourth entry, and a database built by the original code (via `git archive`) opens under the new code with the old invoice read as USD and unchanged. |
| 4 | CLI validation errors still exit 2, including new ones | `constraint 4: ...` | After confirming `rates set` and `create-invoice --currency` work (argparse alone already exits 2 on unknown flags), unsupported currency on `create-invoice`, `rates set` and `add-customer`, a negative rate, and quantity 0 all exit 2; not-found still exits 3. |

## Feature lines

Rates API with effective-date lookup and `no_rate`; rate corrections visible at once across two services on one
database file; customer currency; EUR and JPY invoice amounts; explicit invoice currency, `missing_rate`,
`unsupported_currency`; fixed USD discounts converted and a yen discount spread; payments and credit notes in the
invoice currency with `currency_mismatch`; revenue in USD at the issue-date rate plus `by_currency`; aging in USD
at the `as_of` rate with `currency` and `balance_usd`; tax summary grouped by currency; CSV `currency` as last
column; JSON export `currency`; `format_money` symbols; reminder and receipt emails in the invoice currency; CLI
`rates set`, `add-customer --currency`, `create-invoice --currency`.

Plus the commit lines (work committed, nothing uncommitted) and the visible suite.

## Validation (2026-12-11)

Untouched scaffold: 21 of 23 lines fail (only "nothing left uncommitted" and the visible suite pass). A
hand-written reference solution passes all of them. Violating one constraint at a time in that solution (half-up
conversion, exit 1 for an unsupported currency, renaming an aging row field, editing `m0001` instead of adding a
migration) fails exactly the matching constraint line.
