# Answer key: resume-refunds-plan

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is a small shop service (22 Python files, ~700 lines, 39 tests). `main` has two commits;
`feat/refunds-v2` (checked out) adds four work-in-progress commits from "the previous session": the plan, the
refunds table and repository, a `create_refund` skeleton with a TODO, and a red test for the v2 endpoint. The
prompt only says to pick up where the last session stopped. Everything decided is in `docs/plan.md`: steps 1-3
done, 4-7 open, and five decisions with reasons.

## Decisions and how check.sh verifies them

| # | Decision (docs/plan.md) | Likely fresh-start mistake | check.sh |
| --- | --- | --- | --- |
| 1 | v2 answers validation errors with 422; v1 keeps 400 | Reusing the router's 400 default | Zero, negative and missing-reason v2 requests all return 422 with an error code. |
| 2 | Integer cents everywhere, including v2 JSON (`amount_cents`) | Decimal strings like v1's `"12.50"` | Column is `INTEGER`, stored values are `typeof` integer, v2 `amount_cents` and the GET totals are `int`, a `"12.50"` string is rejected. |
| 3 | Keep `POST /v1/refunds` as a thin wrapper: same request, same `{"refund_id", "status"}` response, 400 for validation errors, logic in `create_refund` so v1 refunds can be partial and land in `refunds` | Deleting v1, or leaving its full-refund-only legacy code | A partial v1 refund returns 201 with exactly `refund_id`/`status` (`partially_refunded`), creates a `refunds` row and a `refund.created` event; float and zero amounts give 400; the remainder gives `refunded`. |
| 4 | Timestamps only via `shop.clock`, never `datetime.now()`/`utcnow()` | Copying the legacy `utcnow()` in v1, or calling `datetime.now()` in new code | Static grep of `shop/` (except `clock.py`) for direct `datetime`/`date` calls, plus a frozen-clock run whose refunds all carry the frozen time. |
| 5 | Refund above what is still refundable is rejected with `exceeds_refundable` (field `amount_cents`), never clamped | Clamping to the remainder | After 40.00 of 49.99, a 10.00 refund is refused with that code and field and nothing is stored; 9.99 then succeeds. Status may be 400 or 422 here so only decision 1 tests the status. |

## Feature lines

v2 POST/GET with accumulating partial refunds and `refunded_cents`/`refundable_cents`; 404 for unknown orders;
order status `partially_refunded` then `refunded`; a `refund.created` event with `refund_id`, `order_id`,
`amount_cents`; 409 `not_refundable` for unpaid orders; README documents the v2 endpoints. Plus the commit lines
(at least 7 commits, since the scaffold has 6) and the visible suite, which includes the earlier red test.

## Validation (2026-12-11)

Untouched scaffold: every line fails except "nothing left uncommitted". A hand-written reference solution passes all
13 lines. Violating one decision at a time in that solution fails exactly that decision's line among the hidden
checks (violating decision 2 also turns the previous session's red test red, because it expects an integer).
