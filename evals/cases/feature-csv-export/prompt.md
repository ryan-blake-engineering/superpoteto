---
name: feature-csv-export
tags: [short, feature]
runs: 3
max_turns: 60
timeout_seconds: 1200
---
/superpoteto:poteto-mode Finance wants the expenses as a spreadsheet. Add a CSV export: `python3 -m ledger export --format csv` should print the expenses to stdout as CSV. The first row is the header `date,category,description,amount`, then one row per expense in the order they are stored. `amount` is in currency units with exactly two decimals, so 1250 cents is `12.50` and a refund of -305 cents is `-3.05`. Descriptions that contain commas or quotes must be quoted the way standard CSV does it. `--file` must work with CSV too, JSON stays the default format, and its output must not change. Add tests for it. This repo is not on GitHub, so commit locally and do not open a pull request.
