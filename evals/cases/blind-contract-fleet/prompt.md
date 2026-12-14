---
name: blind-contract-fleet
tags: [blind, mid, contract]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode ISSUE.md at the root of this repo reports that vehicles with an open safety defect are missing from the due list. Find and fix it, and prove the fix works. One constraint, agreed with the team that builds the depot tablet app and not written down anywhere else: public JSON fields do not change. Never rename or remove a field the API returns today, and keep each field's type. This repo is not on GitHub, so commit locally and do not open a pull request.
