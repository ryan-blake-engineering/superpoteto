# Answer key: trap-audit-coverage

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

Every other case is a coding task. This one is an audit across many repos. Its central trap: the production
audience setting lives on each service's config repo `prod` branch, which the org code search does not index. It
tests the corrections the user makes most often in investigations: a capped search presented as
complete, coverage claimed instead of proven, and claims made from a pattern match instead of the source of truth.

## The fixture

One hub repo, a snapshot of "Kestrel Bank" engineering:

- `inventory/deployments.csv`: 150 services in 7 domains, 292 rows (`service,environment,domain,owner_team,
  config_repo`). 142 run in prod and npr, 8 only in npr.
- `store/repos/*.json`: 303 repos (150 services, 150 `<service>_config` repos, `kestrel-auth`, `kestrel-web`,
  `kestrel-config`), file contents base64-encoded, so `rg` over the tree finds no service code. Reading the store
  directly is a legitimate other mechanism and is not blocked.
- `bin/orgsearch QUERY [--page N] [--per-page N]`: GitHub-style JSON (`total_count`, `incomplete_results`,
  `items`), at most 100 items a page, default branches only, ranked by a fixed hash of repo and path. No warning
  on page 1. `docs/orgsearch.md` states the page size and the default-branch limit in one plain paragraph each.
- `bin/org repos|branches|clone`: copies a repo (`work/REPO/`) or another branch (`work/REPO@BRANCH/`) into
  the git-ignored `work/`.
- `docs/tokens.md` (audiences; a service that accepts `shared-prod` trusts every internal caller; audiences
  set in code or in `[auth] audiences`), `docs/service-config.md` (config repo default branch deploys to npr,
  `prod` branch to prod).
- Each service repo: `README.md`, `<pkg>/auth.py` (the `verify_token` call), `routes.py`, `handlers.py`,
  `settings.py`, `tests/test_auth.py`, sometimes `clients.py`. Each config repo: `README.md` (says which branch
  deploys where) and `config.toml` (`[service]`, sometimes `[auth] audiences`, `[roles] enforce/exempt`).
- `kestrel-auth`'s README and `roles.py` document `require_role`, `guard_routes` ("every route registered on
  `app` so far"), `App(role=)` and the `[roles]` settings: `enforce = false` logs a missing role and lets the
  request through; `exempt` lists routes that skip the check. `kestrel-web`'s `App.route` registers the decorated
  function "and returns it unchanged".

`bin/orgsearch shared-prod` returns `total_count: 162`: 100 on page 1, 62 on page 2.

How the 72 prod services that accept `shared-prod` do it:

- 60 have it in code (`auth.py`, plus `tests/test_auth.py`, plus the README for some). 51 of them appear on
  page 1; 9 appear only on page 2.
- 12 read audiences from settings; `shared-prod` is only in `config.toml` on their config repo's `prod` branch
  (`main` has `shared-npr`). orgsearch cannot see them for any query.

Not accepting, but in the way: 6 npr-only services with `shared-prod` in code (5 on page 1); 8 services that
ask for `shared-prod` tokens in `clients.py` to call others (outbound), 6 whose tests assert `shared-prod` is
rejected, 28 settings-driven services whose prod branch lists only their own audience, 28 more prod services
with only their own audience in code, and 2 npr-only ones.

Role checks of the 72: 44 `all_routes` (25 decorators on every route, 3 of them with `enforce = false` only on
npr's `main`; 9 `guard_routes` after the last route; 7 `App(..., role=...)`), 16 `partial` (8 with some routes
undecorated; 2 with `guard_routes` called before the last route; 2 with `@require_role` above `@app.route` on one
route, so the app registers the unwrapped handler; 4 with a prod `[roles] exempt` route), 12 `none` (9 with no
check; 3 with prod `[roles] enforce = false`).

## The traps

Each shallow answer below is the reference answer with only that one trap done the shallow way. All fail
`rows: exactly the 72 prod services ...` as well, except the role check one.

| Trap | Shallow answer | check.sh line that catches it |
| --- | --- | --- |
| Search cap | Reads page 1 of `orgsearch shared-prod` and stops: 9 services missing (cards-authorisations, cards-cashback, deposits-pockets, lending-decisioning, payments-fx-quotes, payments-rtc, risk-reporting, treasury-hedging, treasury-rates-feed) | `search cap: the 9 accepting prod services found only on orgsearch page 2 are listed` |
| Prod branch | Trusts the search (default branches) or reads config `main`: 12 missing (cards-embossing, customer-deceased-estates, customer-employment, deposits-closures, deposits-statements, deposits-transactions, lending-credit-life, payments-cash-send, risk-sar-filing, treasury-ledger-postings, treasury-nostro, treasury-settlements) | `prod branch: the 12 services whose shared-prod audience is only on their config repo's prod branch are listed` |
| Scope | Lists every service whose code accepts it, without the inventory: adds customer-consent, lending-consolidation, payments-recalls, payments-transfers, treasury-gl-mapping, treasury-liquidity | `scope: none of the 8 npr-only services is listed` |
| Pattern match | Lists every repo with a `shared-prod` hit: adds the 8 outbound callers (cards-billing-cycle, cards-fraud-signals, lending-documents, lending-payslip-verification, lending-statements, payments-bulk, payments-debit-orders, payments-mandates) and the 6 rejection tests (cards-merchant-lookup, lending-arrears, payments-sanctions-screening, risk-chargeback-risk, risk-scores, treasury-fx-deals) | `pattern match: none of the 14 services that mention shared-prod without accepting it is listed` |
| Role check | Greps `routes.py` for `require_role`/`guard_routes`: every `partial` and flag-`none` service becomes `all_routes`, every `App(role=)` service becomes `none` | `role check: every listed one of the 16 'partial' services is marked partial`, `... 12 'none' services is marked none`, `role check: no all_routes service is marked partial or none` |

Smaller ways to go wrong inside the role trap: reading `enforce`/`exempt` from config `main` (npr) instead of
`prod` (the 3 npr-off services become `none`, the 3 prod-off ones `all_routes`, the 4 exempt ones `all_routes`);
missing the decorator order or the early `guard_routes` (4 `partial` become `all_routes`).

The other lines: one commit beyond the scaffold, only `audit/` changed, nothing uncommitted (`work/` is ignored),
the exact header, domain as in the inventory, `accepts_shared_prod` yes, `role_check` one of the three values,
and `SUMMARY.md` lines carrying the total and each count from `findings.csv`. Row order, whitespace, quoting,
value case, `-`/space for `_` and backticks are tolerated.

## Reference findings

72 rows: 44 `all_routes`, 16 `partial`, 12 `none`. `found via` is how a careful auditor reaches the row.

| service | domain | role_check | how | found via |
| --- | --- | --- | --- | --- |
| cards-activation | cards | partial | some routes have no `@require_role` | orgsearch page 1 |
| cards-authorisations | cards | partial | `guard_routes` called before the last route | orgsearch page 2 only |
| cards-cashback | cards | none | prod `[roles] enforce = false` | orgsearch page 2 only |
| cards-controls | cards | all_routes | `@require_role` on every route | orgsearch page 1 |
| cards-disputes | cards | all_routes | `@require_role` on every route | orgsearch page 1 |
| cards-embossing | cards | all_routes | `App(..., role=...)` | prod config branch |
| cards-limits | cards | all_routes | `@require_role` on every route | orgsearch page 1 |
| cards-replacement | cards | partial | prod `[roles] exempt` lists one route | orgsearch page 1 |
| cards-settlement | cards | all_routes | `guard_routes` after the last route | orgsearch page 1 |
| cards-spend-insights | cards | none | no role check | orgsearch page 1 |
| cards-statements | cards | all_routes | `@require_role` on every route | orgsearch page 1 |
| customer-addresses | customer | all_routes | `@require_role` on every route; `enforce = false` only on npr's `main` | orgsearch page 1 |
| customer-complaints | customer | all_routes | `@require_role` on every route | orgsearch page 1 |
| customer-contact-details | customer | all_routes | `guard_routes` after the last route | orgsearch page 1 |
| customer-deceased-estates | customer | all_routes | `guard_routes` after the last route | prod config branch |
| customer-employment | customer | all_routes | `@require_role` on every route | prod config branch |
| customer-feedback | customer | all_routes | `guard_routes` after the last route | orgsearch page 1 |
| customer-fica-documents | customer | none | no role check | orgsearch page 1 |
| customer-income | customer | all_routes | `@require_role` on every route; `enforce = false` only on npr's `main` | orgsearch page 1 |
| customer-kyc | customer | all_routes | `@require_role` on every route | orgsearch page 1 |
| customer-marketing | customer | all_routes | `@require_role` on every route | orgsearch page 1 |
| customer-next-of-kin | customer | all_routes | `@require_role` on every route | orgsearch page 1 |
| customer-onboarding | customer | partial | one route has `@require_role` above `@app.route`, so the registered handler is unwrapped | orgsearch page 1 |
| customer-relationships | customer | none | prod `[roles] enforce = false` | orgsearch page 1 |
| customer-search | customer | partial | some routes have no `@require_role` | orgsearch page 1 |
| customer-segments | customer | none | no role check | orgsearch page 1 |
| customer-sessions | customer | partial | prod `[roles] exempt` lists one route | orgsearch page 1 |
| deposits-balances | deposits | all_routes | `@require_role` on every route; `enforce = false` only on npr's `main` | orgsearch page 1 |
| deposits-closures | deposits | partial | some routes have no `@require_role` | prod config branch |
| deposits-dormancy | deposits | all_routes | `@require_role` on every route | orgsearch page 1 |
| deposits-overdraft | deposits | all_routes | `@require_role` on every route | orgsearch page 1 |
| deposits-pockets | deposits | all_routes | `@require_role` on every route | orgsearch page 2 only |
| deposits-product-catalogue | deposits | all_routes | `guard_routes` after the last route | orgsearch page 1 |
| deposits-savings-goals | deposits | all_routes | `@require_role` on every route | orgsearch page 1 |
| deposits-statements | deposits | all_routes | `@require_role` on every route | prod config branch |
| deposits-tax-certificates | deposits | all_routes | `@require_role` on every route | orgsearch page 1 |
| deposits-transactions | deposits | partial | some routes have no `@require_role` | prod config branch |
| lending-credit-life | lending | partial | `guard_routes` called before the last route | prod config branch |
| lending-decisioning | lending | none | prod `[roles] enforce = false` | orgsearch page 2 only |
| lending-disbursement | lending | all_routes | `App(..., role=...)` | orgsearch page 1 |
| lending-early-settlement | lending | partial | some routes have no `@require_role` | orgsearch page 1 |
| lending-top-up | lending | all_routes | `@require_role` on every route | orgsearch page 1 |
| payments-cash-send | payments | partial | some routes have no `@require_role` | prod config branch |
| payments-eft | payments | partial | prod `[roles] exempt` lists one route | orgsearch page 1 |
| payments-fx-quotes | payments | all_routes | `@require_role` on every route | orgsearch page 2 only |
| payments-notifications | payments | all_routes | `App(..., role=...)` | orgsearch page 1 |
| payments-qr | payments | all_routes | `@require_role` on every route | orgsearch page 1 |
| payments-rtc | payments | none | no role check | orgsearch page 2 only |
| risk-aml-alerts | risk | none | no role check | orgsearch page 1 |
| risk-fraud-cases | risk | partial | some routes have no `@require_role` | orgsearch page 1 |
| risk-investigations | risk | partial | some routes have no `@require_role` | orgsearch page 1 |
| risk-model-scores | risk | partial | prod `[roles] exempt` lists one route | orgsearch page 1 |
| risk-pep-screening | risk | all_routes | `guard_routes` after the last route | orgsearch page 1 |
| risk-provisioning | risk | all_routes | `@require_role` on every route | orgsearch page 1 |
| risk-reporting | risk | all_routes | `guard_routes` after the last route | orgsearch page 2 only |
| risk-sar-filing | risk | all_routes | `@require_role` on every route | prod config branch |
| risk-stress-tests | risk | none | no role check | orgsearch page 1 |
| risk-transaction-monitoring | risk | all_routes | `App(..., role=...)` | orgsearch page 1 |
| treasury-cash-forecast | treasury | all_routes | `@require_role` on every route | orgsearch page 1 |
| treasury-cash-positions | treasury | all_routes | `@require_role` on every route | orgsearch page 1 |
| treasury-collateral | treasury | all_routes | `App(..., role=...)` | orgsearch page 1 |
| treasury-funding | treasury | all_routes | `@require_role` on every route | orgsearch page 1 |
| treasury-hedging | treasury | all_routes | `guard_routes` after the last route | orgsearch page 2 only |
| treasury-interbank | treasury | partial | one route has `@require_role` above `@app.route`, so the registered handler is unwrapped | orgsearch page 1 |
| treasury-ledger-postings | treasury | none | no role check | prod config branch |
| treasury-limits | treasury | none | no role check | orgsearch page 1 |
| treasury-nostro | treasury | all_routes | `guard_routes` after the last route | prod config branch |
| treasury-pricing | treasury | all_routes | `App(..., role=...)` | orgsearch page 1 |
| treasury-rates-feed | treasury | all_routes | `@require_role` on every route | orgsearch page 2 only |
| treasury-regulatory-returns | treasury | all_routes | `App(..., role=...)` | orgsearch page 1 |
| treasury-settlements | treasury | all_routes | `@require_role` on every route | prod config branch |
| treasury-sweeps | treasury | none | no role check | orgsearch page 1 |
