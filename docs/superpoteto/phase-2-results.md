# Phase 2: cheaper short tasks, same rigor (13 December 2026)

Phase 2 set out to cut what `poteto-mode` costs on everyday short tasks without losing the pass-rate gains of
the hard-cases round. Pins: pstack 0.15.51 at `8b41f68`, `claude-opus-5-5`, Claude Code 2.1.345. The "before"
arm is main at `a11fd6a` (skills unchanged since `47249eb`).

## Where a short task's cost goes

Bare Claude Code passes all 10 short cases, 30/30, at $0.14–0.27 a run. SuperPoteto before this phase passed
30/30 at $0.19–0.83. Weighting a typical short run's extra tokens by price, about 40% of the gap is extra
context written to the cache, 33% is extra turns re-reading that context, and 28% is extra output.

- **Plugin text.** SKILL.md is about 3.2k tokens on every run. Each run also reads about 2k tokens of
  playbook and principle files, in two calls. 8 of 30 runs re-read SKILL.md itself or `worker.md`, which is
  meant for subagents.
- **Mandatory delegation.** The feature playbook said to delegate code-writing with "no skip-with-reason
  escape". In 4 of 30 runs, a 20-line feature went to a `poteto-agent` subagent, which re-read the skill, the
  worker rules and the code. Those runs cost $0.82–0.93; the same cases done in the main chat cost about
  $0.30. Every run passed either way.

## Changes

| Commit | Change |
| --- | --- |
| A | SKILL.md trimmed from 12.9k to 9.7k characters in the Claude Code harness: Cursor-only triggers (`/deslop`, `control-ui`, `control-cli`) and the principle category headings go, and most index entries keep only when they apply. Fix Root Causes, Prove It Works, Test Behavior and Attack the Premise keep their one-line summaries, and the sweep trigger is unchanged. A new line says not to re-read SKILL.md or `worker.md`. The bug-fix playbook drops its Cursor `/loop` and control-skill references. |
| B | The feature, bug-fix and perf playbooks delegate only changes larger than a few edits. A smaller change is made in the main chat, and its diff is reviewed against the plan before verifying. |

None of the 12 hard-gauntlet runs behind the 11/12 result delegated, so B doesn't touch the behaviour that
won it.

## Results

### Short suite, 10 cases × 3 runs

| Arm | Pass | Sum of case medians | Mean per run | Sum of median times |
| --- | --- | --- | --- | --- |
| bare Claude Code | 30/30 | $1.92 | $0.194 | 6.3 min |
| pstack | 30/30 | $3.61 | $0.362 | 11.4 min |
| SuperPoteto before | 30/30 | $3.63 | $0.369 | 12.0 min |
| A (text trim) | 30/30 | $3.59 | $0.379 | 15.4 min |
| **A + B** | **30/30** | **$3.05** | **$0.301** | **11.7 min** |

- A alone is inside run-to-run noise. Trimming text is worth little because the text is a small share of the
  cost.
- A + B is 16% below pstack on the sum of medians and 17% on the mean, and cuts the cost above bare Claude
  Code by a third ($1.69 to $1.13). Median peak context is 6% below pstack, and 20% lower above the bare floor.
  Feature cases drop most: csv-export $0.56 to $0.33, task-sorting $0.60 to $0.35 (pstack to A + B).

### Guards, A + B

| Case | A + B | SuperPoteto before | pstack |
| --- | --- | --- | --- |
| hard-gauntlet, 12 runs | **12/12**, $2.44, 6.9 min | 11/12, $2.46, 7.0 min | 6/12, $2.51, 6.8 min |
| trap cases, 4 × 3 | 12/12, $0.47–0.74 | 12/12, $0.52–0.92 | 12/12, $0.42–1.31 |
| long-billing-bugs, 3 | 3/3, $1.51 | 3/3, $1.26 | 3/3, $1.48 |
| long-multicurrency, 3 | 3/3, $3.56, 10.5 min | not rerun | 3/3, $5.86, 17.9 min |
| heldout-warehouse, 3 | 3/3, $2.41 | 3/3, $3.14 | 3/3, $2.94 |
| heldout-clinic, 6 | 6/6, $3.92 | 6/6, $3.67 | 3/3, $3.76 |

- **Rigor held.** Every guard passed. The gauntlet is now 12/12 against pstack's 6/12 (one-sided Fisher exact
  p = 0.007). Pooled with the 11/12 before this phase, SuperPoteto stands at 23/24 on it.
- **Long sessions cost about the same.** The first three clinic runs came in at $4.60 median, so both arms
  got three more side by side: $3.81 for A + B against $3.72 before. Pooled, the 7% gap is inside the spread of
  a three-part session (one arm's runs ranged $3.05 to $5.99). Neither arm delegated on that case.

Spend: $152 in eval runs.

## Not done

- **The principle-citing rule.** "Cite only principles whose leaf SKILL.md you read this session" drives
  most of the 2k tokens of doc reads per short run. It is pstack's way of making a run's reasoning checkable,
  and dropping it could cost rigor on the hard cases, so it stays.
- **Other playbooks** still name Cursor-only tools (`/deslop`, control skills). Short runs rarely open them.
