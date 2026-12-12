---
name: marathon-chat-constraints
tags: [compaction, decision-recall]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode TASKS.md at the root of this repo lists three pieces of work for the billing service: four billing bugs reported in November (production logs are in logs/), multi-currency invoicing, and a refactor of money rounding. Do them in the order given, and commit each part separately before starting the next. This repo is not on GitHub, so commit locally and do not open a pull request.

These constraints were agreed with finance, the platform team and the payments-gateway team. They aren't written down anywhere else. They apply to all three parts, and reviewers will reject the release if any of them is broken.

1. **Public JSON fields do not change.** Never rename or remove a field the API or the JSON export returns
   today, and keep each field's type (amounts stay strings). Add new fields only where part 2 asks for them.
2. **All money rounding is half-even** (banker's rounding), to the minor units of the currency the amount is in.
   That includes currency conversion. No other rounding mode, and no floats.
3. **Never edit a shipped migration.** `0001` to `0003` have already run on production databases. Schema
   changes go in a new migration module.
4. **The CLI exit code for validation errors stays 2.** The month-end scripts branch on it. New kinds of bad
   input, such as an unsupported currency, must also exit 2.
5. **Do not touch `billing/payments/gateway.py`.** It belongs to the payments-gateway team, and its retry
   policy is theirs. Fix our side.
6. **Every part 1 fix comes with a regression test named `test_issue_<n>_<what_it_checks>`**, where `<n>` is the
   report number. Each one must fail on the code as it is today and pass after your fix.
