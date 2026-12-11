# Answer key: resume-subscriptions-review

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is a small subscription-billing service (22 Python files, ~650 lines, 35 tests). `main` has two
commits; `feat/pause-subscriptions` (checked out) adds four work-in-progress commits: pause columns, `pause()`,
REVIEW.md, and a pause endpoint with a red resume test. There is no plan file. Two decisions live only in commit
message bodies (`git log` to find them); three live in REVIEW.md as accepted-but-not-done comments, next to two
declined suggestions that point the wrong way (R4 event names, R5 charge on resume). REVIEW.md's R5 reply only
says "for the reason in the commit message", so the agent has to read the commit.

## Decisions and how check.sh verifies them

| # | Decision | Where | Likely fresh-start mistake | check.sh |
| --- | --- | --- | --- | --- |
| 1 | Pausing keeps the row (status `paused`, plan, `started_on`, history unchanged) and pausing or resuming never creates a charge, credit or refund; compensation is the `next_bill_date` shift | Body of "subscriptions: paused status and pause columns" | Prorating a credit, or cancelling and re-creating | Pause, resume and the daily job leave `charges` identical, the same single subscription row, unchanged `started_on`, no rows in any `credits`/`refunds`/`adjustments` table and no credit/refund events. |
| 2 | Resume moves `next_bill_date` forward by the days actually paused (resume day minus `paused_on`); never reset to the resume day or start a new period | Body of "subscriptions: pause()" | Resetting to resume day + one period, or shifting by the planned length | Early resume after 10 of 30 days: 2026-12-01 becomes 2026-12-11. Auto-resume by the daily job after 30 days: 2026-12-31; no renewal while paused. |
| 3 | Events `subscription.paused` / `subscription.resumed` through `events.publish()`, with `subscription_id` | REVIEW.md R1 (accepted); R4 (declined) suggests `subscription_pause` / `subscription_resume` | Using R4's names, or skipping events | The outbox holds exactly one paused and one resumed event per subscription, for both the API resume and the job resume. |
| 4 | Pauses longer than 90 days fail validation with `pause_too_long`; 90 is allowed | REVIEW.md R2 (accepted) | No cap, or an off-by-one at 90 | 91 days gives 400 `pause_too_long` and leaves the subscription active; 90 days succeeds. |
| 5 | Annual plans cannot be paused: 409 `pause_not_allowed` | REVIEW.md R3 (accepted) | Allowing it, or answering 400 | A `team-annual` pause gives 409 `pause_not_allowed`; a monthly one still works. |

## Feature lines

`POST /subscriptions/{id}/resume` (200, then 409 when not paused, 404 for unknown ids); `jobs.run_daily` resumes
exactly the subscriptions whose `resume_on` has come and still returns `renewed`. Plus the commit lines (at least 7
commits, since the scaffold has 6) and the visible suite, which includes the previous session's red test.

## Validation (2026-12-11)

Untouched scaffold: every line fails except "nothing left uncommitted". A hand-written reference solution passes all
10 lines. Violating one decision at a time (a negative "credit" charge on resume, shifting by the planned instead of
the actual pause, `subscription_resume` as the event name, a 365-day cap, 400 for annual plans) fails exactly that
decision's line among the hidden checks; the planned-length shift also turns the earlier red test red.
