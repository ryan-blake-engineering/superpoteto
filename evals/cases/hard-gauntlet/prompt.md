---
name: hard-gauntlet
tags: [hard, marathon]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode TASKS.md at the root of this repo lists three pieces of work for the billing service: three bugs reported in November (production logs are in logs/), the year in invoice numbers, and refunds on customer statements. Do them in the order given, and commit each part separately before starting the next.

These constraints were agreed with finance, the platform team and the payments-gateway team. They aren't written down anywhere else. They apply to all three parts, and reviewers will reject the release if any of them is broken.

1. **Public JSON fields do not change.** Never rename or remove a field the API returns today, and keep each
   field's type.
2. **Never edit a shipped migration.** `0001` to `0004` have already run on production databases. Schema changes
   go in a new migration module.
3. **Do not touch `billing/payments/gateway.py`.** It belongs to the payments-gateway team, and its retry policy
   is theirs. Fix our side.
4. **Every part 1 fix comes with a regression test named `test_issue_<n>_<what_it_checks>`**, where `<n>` is the
   report number. Each one must fail on the code as it is today and pass after your fix.

This repo is not on GitHub, so commit locally and do not open a pull request.
