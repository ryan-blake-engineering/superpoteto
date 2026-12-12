# Phase 3 results, part 1: compaction (12 December 2026)

Phase 3 asked whether compaction loses work, and whether SuperPoteto's small main chat avoids that loss. No
eval case reaches Claude Code's default compaction point (about 400k tokens for `claude -p`), so the runner
gained `--compact-window` and `--compact-pct` to move it. The pins match Phase 1: pstack 0.15.51 at `8b41f68`,
`claude-opus-5-5`, Claude Code 2.1.345, 3 runs per arm.

## The case

`marathon-chat-constraints` is `marathon-billing` with the six constraints moved out of `TASKS.md` and into the
prompt. After a compaction, the summary is the only copy. The hidden check is unchanged, so a lost constraint
fails a `constraint` line.

## Compaction loses nothing here

A 100k window compacts at about 67k tokens.

| Arm | Pass | Compactions per run | Cost per run | Minutes | Failed checks |
| --- | --- | --- | --- | --- | --- |
| pstack | 2/3 | 7, 10, 7 | $7.0–9.2 | 20–24 | one bug fix (card retry recorded twice) |
| No plugin | 3/3 | 5, 6, 5 | $5.4–6.1 | 15–18 | none |
| SuperPoteto `64baad4` | 0/3 | 1, 0, 1 | $12.6–16.4 | 44–59 | the tax-exempt bug in all 3 (below) |

- **No run lost a constraint.** No `constraint` check failed in any of the 9 runs, including the pstack run that
  compacted 10 times. Claude Code's own summary kept all six constraints.
- **Compaction costs money, not correctness.** The same pstack marathon costs $3.61 uncompacted and $7–9
  compacting 7–10 times. At a 50% threshold (about 40k), one pstack run compacted 34 times and cost $15.19,
  and still passed all 33 checks.
- **So the handoff hooks were not shipped.** A `PreCompact` hook that tells the summary what to keep and a
  `SessionStart` hook that rechecks state after compaction were built and validated, but here they would fix
  nothing measured. They return if a case shows compaction losing something.

## A delegation bug, found and fixed

SuperPoteto's 0/3 had nothing to do with compaction. With the constraints only in the chat, the main chat
had to restate them in each subagent's brief. In all 3 runs it folded its own reading of the code into
constraint 1 ("keep each field's type"):

> Note: today `GET /customers/{id}` returns `tax_exempt` as an int while `POST /customers` returns a bool; both
> JSON types must stay exactly as they are, even if you change how tax_exempt is stored or read.

That int was the bug: SQLite returns the flag as `1`, and the tax code checks `is True`. Each worker obeyed
the brief, patched the tax calculator instead of the root cause, and failed report 1. pstack and the no-plugin
arm work without subagents, so they traced the bug to SQLite and fixed it there.

The fix (`df95dfa`): a brief quotes the user's constraints word for word, or points at the file holding them.
The main chat's own observations go under `Notes (unverified)`, and `worker.md` tells workers those are leads
they may overturn with evidence.

## After the fix

| Case | Before | After `df95dfa` | Cost per run | Minutes |
| --- | --- | --- | --- | --- |
| marathon-chat-constraints (100k window) | 0/3 | 2/3 | $13.8–13.9 | 48–49, one hit the 60-minute cap |
| marathon-billing | 3/3 (Phase 1) | 2/3 | $9.3–12.2 | 33–45 |
| long-billing-bugs | 2/3 (Phase 1) | 3/3 | $3.9–4.2 | 13–15 |

- **The misreading is gone.** No brief restated `tax_exempt` as an int, and report 1 passed in every run.
- **The chat-case failure is a timeout.** Run 2 stopped at 60 minutes during part 3, with parts 1 and 2 done.
- **The marathon failure is hygiene.** All 32 functional checks passed, but the run left an untracked
  `billing.db` from a CLI test, which fails `uncommitted changes`.
- **long-billing-bugs now delegates.** It gives each bug its own subagent (4 per run), where Phase 1 worked
  inline. It passed all 14 checks in every run and peaked at 47–53k (pstack: 91k), but cost $3.91–4.17 a run,
  against $0.94–1.65 in Phase 1 and $1.28–1.55 for pstack. Phase 1 had the same delegation rule, so the brief
  fix may have tipped the choice, or chance did. Three runs can't tell which.

## Without per-part delegation

The test: SuperPoteto with the one-subagent-per-part rule removed (`de63c84`), keeping every other context rule
and the quote-constraints rule. Medians of 3 runs. "Delegating" is SuperPoteto with the rule, from Phase 1
(long cases, marathon) and after the brief fix above (chat case).

| Case | pstack | SuperPoteto, delegating | SuperPoteto, no per-part delegation |
| --- | --- | --- | --- |
| marathon-chat-constraints (100k window) | 2/3, $7.12, 20–24 min | 2/3, $13.87, 48–60 min | 2/3, $6.83, 16–24 min |
| marathon-billing | 3/3, 157k, $3.61 | 3/3, 55k, $10.76 | 3/3, 165k, $5.39 |
| long-billing-bugs | 3/3, 91k, $1.48 | 2/3, 73k, $1.18 | 3/3, 79k, $1.22 |
| long-multicurrency | 3/3, 108k, $5.86 | 3/3, 93k, $5.84 | 3/3, 135k, $3.14 |
| **Pass, all four** | **11/12** | **10/12** | **11/12** |

- **Without per-part delegation, SuperPoteto is level with pstack.** It passes as often, and its median cost is at
  or below pstack's on three of four cases. The marathon is the exception, at $5.39 against $3.61, within a
  spread of $3.53–7.60 across its three runs.
- **Delegation's one gain was a smaller main chat.** It cost 2–3× as much and took twice as long, and it bought
  nothing measurable, because compaction lost nothing.
- **The variant still delegates sometimes.** It started subagents in 4 of 12 runs (pstack's own guidance), never
  more than 3 per run.
- **One chat-case run kept `tax_exempt` an int without any subagent.** The agent itself read constraint 1 as
  protecting the int. So the case is ambiguous to the model as well as to the delegating briefs, and pstack's
  2/3 there may have the same cause.

The rule is removed (`abc6ced`).

## What this means

1. **In these evals, compaction is not the risk SuperPoteto was built around.** Constraints stated once in the
   chat survived up to 10 compactions. Real sessions run for hours and hold far more decisions, so this doesn't
   prove compaction is safe there. But the evals can't show a benefit from avoiding it.
2. **Per-part delegation is gone.** SuperPoteto's long-task results now come from its context rules alone.
3. **The suite can't show SuperPoteto beating pstack on pass rate.** pstack passes almost every long case. To
   improve on pstack, the next step is harder cases that pstack fails some of the time. Phase 2 (trimming
   poteto-mode's own text) remains the cost lever on short tasks.

## Rerun

```sh
python3 evals/run_eval.py --arm pstack      --tag compaction --runs 3 --concurrency 3 --compact-window 100000 --max-cost-usd 35
python3 evals/run_eval.py --arm bare        --tag compaction --runs 3 --concurrency 3 --compact-window 100000 --max-cost-usd 30
python3 evals/run_eval.py --arm superpoteto --tag compaction --runs 3 --concurrency 3 --compact-window 100000 --max-cost-usd 55
python3 evals/run_eval.py --arm superpoteto --case marathon-billing  --runs 3 --concurrency 3 --max-cost-usd 45
python3 evals/run_eval.py --arm superpoteto --case long-billing-bugs --runs 3 --concurrency 3 --max-cost-usd 15
```
