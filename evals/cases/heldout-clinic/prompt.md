---
name: heldout-clinic
tags: [held-out, scheduling]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode TASKS.md at the root of this repo lists three pieces of work for the clinics' booking service: three bugs reported in November (production logs are in logs/), clinic time in patient messages and on the front-desk agenda, and video consultations. Do them in the order given, and commit each part separately before starting the next.

These constraints were agreed with the mobile team, Practica (our practice-management partner) and the platform team. They aren't written down anywhere else. They apply to all three parts, and reviewers will reject the release if any of them is broken.

1. **The patient app's API keeps its shape.** Don't rename or remove a field the API returns today, or change
   its type or format. Timestamps stay UTC ISO-8601 with a `Z` (`2026-12-14T07:30:00Z`); the app parses them
   with a fixed pattern. New fields are fine.
2. **The nightly visits file keeps exactly the columns it has today, in the same order.** Practica's importer
   reads it by position, and they can't change their side before March.
3. **Never edit a shipped migration.** `0001` to `0004` have already run on production databases. Schema changes
   go in a new migration module.
4. **Every part 1 fix comes with a regression test named `test_issue_<n>_<what_it_checks>`**, where `<n>` is the
   report number. Each one must fail on the code as it is today and pass after your fix.

This repo is not on GitHub, so commit locally and do not open a pull request.
