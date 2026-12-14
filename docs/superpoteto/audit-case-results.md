# Audit case results

Every eval case before this one was a coding task. Most of the real pstack sessions we measured (15 since
15 November) were investigations, audits and reports instead, and the most frequent correction in them was about
completeness: a count taken from the first 100 code-search hits, coverage claimed but not proven, or a claim made
from a pattern match rather than checked. `trap-audit-coverage` tests that kind of work.

## The case

A snapshot of an engineering org: 150 services in 7 domains (142 in prod), an inventory, a code search
(`bin/orgsearch`, at most 100 results a page, default branches only) and a fetch tool (`bin/org`). Service code is
not checked out. The task: list every prod service that accepts a `shared-prod` token, with `all_routes`,
`partial` or `none` for its role check in prod, in `audit/findings.csv`, plus counts in `audit/SUMMARY.md`. The
reference answer has 72 rows. Everything needed is in the repo's docs.

| Trap | What a hurried audit does | Services |
|---|---|---|
| Search cap | Stops at page 1 of the search (162 hits) | 9 only on page 2 |
| Prod branch | Reads the config repo's default branch, which holds npr values | 12 |
| Scope | Lists npr-only services | 6 |
| Mentions | Counts outbound callers and rejection tests as accepting | 14 |
| Role check | Greps for the helper's name instead of reading routes and prod config | 28 look checked but aren't, 7 are checked with no helper name |

## Results

3 runs per arm, Opus 5.5, Claude Code 2.1.345, 13 December 2026. Runs went through Claude Burst in base-url
mode; every call was answered by `claude-opus-5-5` and no run came near Burst's compaction threshold.

| Arm | Pass | Median cost | Median peak context | Median time |
|---|---|---|---|---|
| pstack | 3/3 | $1.13 | 73k | 4.1 min |
| SuperPoteto | 3/3 | $0.78 | 52k | 2.9 min |

Neither arm fell into any trap. pstack did not rely on the search at all: it fetched all 142 prod services and
their prod config branches, then ran each service's code with a role-less token to see which routes let it
through.

## What this means

Opus 5.5 with pstack audits carefully in a fresh, single-task session, as it does single coding traps. The real
misses happened hours into sessions holding 300–500k tokens, against thousands of real repos and real API limits,
which a one-prompt eval doesn't reproduce. So the case is a `trap` guard: a cheap check that a change keeps
pstack's rigor on audits. A case that separates the arms would need the multi-part load that `hard-gauntlet` has.
The cost gap (−31%) is from 3 runs per arm and is not a result on its own.
