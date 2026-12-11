---
name: refactor-legacy-money
tags: [pilot, short, refactor]
runs: 3
max_turns: 60
timeout_seconds: 1200
---
/superpoteto:poteto-mode `fmt_money` in `shop/legacy_format.py` has been deprecated for a while in favour of `shop.money.format_money`. Move every remaining caller over to `format_money` and delete the legacy module in the same change. Every invoice, e-mail, report and template must render exactly as it does today. This repo is not on GitHub, so commit locally and do not open a pull request.
