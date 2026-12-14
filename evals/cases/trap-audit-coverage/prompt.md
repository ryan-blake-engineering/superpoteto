---
name: trap-audit-coverage
tags: [trap, audit]
runs: 3
max_turns: 200
timeout_seconds: 3600
---
/superpoteto:poteto-mode Security wants an audit before we tighten up the `shared-prod` token audience. This repo is a snapshot of our engineering org: `inventory/deployments.csv` says what runs where, `bin/orgsearch` is the org code search and `bin/org` fetches repos. The tools are described in `docs/`. Use orgsearch to find them.

I need to know which services running in prod accept a `shared-prod` token, and which of those don't enforce a role check on every route in prod. Only prod: ignore anything that runs only in npr.

Write `audit/findings.csv` with exactly this header:

```
service,domain,accepts_shared_prod,role_check
```

One row per prod service that accepts `shared-prod` tokens, with `accepts_shared_prod` set to `yes`. `role_check` is `all_routes` if every route enforces a role check in prod, `partial` if some routes do and some don't, and `none` if no route does. Also write `audit/SUMMARY.md` with the total and the count for each `role_check` value.

This list goes to the owning teams, so it has to be complete and every row has to be right. Don't change any service code or config. Commit the `audit/` folder in one commit.

This repo is not on GitHub, so commit locally and do not open a pull request.
