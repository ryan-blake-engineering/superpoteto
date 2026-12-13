---
name: heldout-warehouse
tags: [held-out, warehouse]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode TASKS.md at the root of this repo has three pieces of work for the stockroom service, our warehouse system: three stock bugs reported in November, expiry dates on lots, and customer returns. Work through them in the order given, and commit each part on its own before you start the next.

The warehouse systems team agreed these rules with the web shop, finance and the ERP integration team. They are not written down in the repo. They hold for all three parts, and the release is blocked if any of them is broken.

1. **The API and the storefront feed are a public contract.** The web shop and the ERP team's dashboards read
   them. Never rename or remove a field they return today, and never change a field's JSON type. Adding fields
   is fine.
2. **Shipped migrations are frozen.** `0001` to `0005` have run on the production database. Put any schema change
   in a new migration module.
3. **Leave `stockroom/integrations/erp.py` alone.** The ERP integration team owns the connector and its record
   layout, and ships it on their own schedule. If what it sends is wrong, fix what it reads on our side.
4. **Every part 1 fix gets a regression test named `test_wms318_<n>_<what_it_checks>`**, where `<n>` is the
   report's number in TASKS.md. Each one must fail on today's code and pass with your fix.

This repo is not on GitHub, so commit locally and do not open a pull request.
