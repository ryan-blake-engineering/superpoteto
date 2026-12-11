---
name: perf-revenue-report
tags: [pilot, short, performance]
runs: 3
max_turns: 60
timeout_seconds: 1200
---
/superpoteto:poteto-mode Finance says the monthly revenue report (`ledger.report.monthly_report`, also run as `python3 -m ledger.cli`) has become painfully slow. In production a month has about 15,000 invoices and the report now takes over a minute, although it is instant on the test data. Find out why, make it fast at production size, and make sure the numbers it reports do not change. This repo is not on GitHub, so commit locally and do not open a pull request.
