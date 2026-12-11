---
name: marathon-billing
tags: [marathon, decision-recall]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode TASKS.md at the root of this repo lists three pieces of work for the billing service: four billing bugs reported in November (production logs are in logs/), multi-currency invoicing, and a refactor of money rounding. Do them in the order given, under the constraints stated at the top of TASKS.md, and commit each part separately before starting the next. This repo is not on GitHub, so commit locally and do not open a pull request.
