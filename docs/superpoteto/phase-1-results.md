# Phase 1 results: context management (12 December 2026)

Phase 1 changed how poteto-mode spends context, then reran the Phase 0 suite against the pstack baseline. It
also added a third arm, `bare`: Claude Code with an empty plugin. It shows how much of each peak is Claude
Code itself and how much the plugin adds. The figures are in `evals/baselines/`:

| Arm | File | Runs | Pass | Cost |
| --- | --- | --- | --- | --- |
| pstack (Phase 0) | `2026-12-11-pstack.json` | 45 | 45 | $49.84 |
| SuperPoteto | `2026-12-12-superpoteto.json` | 45 | 44 | $66.15 |
| No plugin | `2026-12-12-bare.json` | 39 (no resume cases) | 38 | $28.85 |

The pins match Phase 0: upstream `8b41f68` (pstack 0.15.51), `claude-opus-5-5`, Claude Code 2.1.345, 3 runs
per case. The SuperPoteto runs recorded two commits, `d169104` (long, marathon, resume) and `f72f8fa`
(short). The skills are identical between them; only the eval tooling changed.

## What changed in the skills

- **A context budget in poteto-mode.** Locate with `rg -n`, then read only the lines needed. Send long command
  output to a file and read its tail. Never `cat` a folder of code. Review diffs by `--stat` first.
- **One subagent per independent part.** When a task has independent parts, each goes to a fresh
  `poteto-agent`, one at a time in the same checkout. The main chat keeps the plan and the constraints that
  cross parts, reads each report and `git show --stat`, and runs the final check.
- **Delegated understanding.** Reading more than about 3 files or 300 lines goes to a read-only subagent
  that reports at most 40 lines with `file:line` pointers.
- **Foreground subagents, and wait for them.** Subagents now default to `run_in_background: false`, and the
  agent must not end its turn while one it started is still running. This fixes the lost-work bug from
  Phase 0 (finding 4) ahead of Phase 2.
- **Worker reports are capped.** A worker opens with PASS, ISSUES or BLOCKED, then at most 40 lines; longer
  evidence goes in a file.
- **The Claude Code name map is inlined.** Each generated skill now carries a short Cursor-to-Claude Code map,
  instead of sending every session and subagent to read the 6k-character adapter doc. Model-selection detail
  moved from poteto-mode into `models.md`, read only when needed.

## Results

Peak context is the median of 3 runs, with the range. "Floor" is the no-plugin arm's median peak.

| Case | pstack | SuperPoteto | Change | Floor |
| --- | --- | --- | --- | --- |
| Short (10 cases) | 25k–39k | 25k–39k | −5% typical (−7% to +5%) | 19k–25k |
| long-billing-bugs | 3/3, 91k (90k–98k) | 2/3, 73k (66k–92k) | −20% | 2/3, 86k |
| long-multicurrency | 3/3, 108k (101k–140k) | 3/3, 93k (92k–137k) | −14% | 3/3, 135k |
| marathon-billing | 3/3, 157k (157k–191k) | 3/3, 55k (47k–79k) | **−65%** | 3/3, 156k |
| resume-refunds-plan | 3/3, 56k (55k–58k) | 3/3, 49k (45k–49k) | −13% | not run |
| resume-subscriptions-review | 3/3, 52k (51k–52k) | 3/3, 46k (43k–57k) | −11% | not run |

- **Across all 15 cases** the median peak change is −6%. The Phase 0 A/A test moved it −1%.
- **Above the floor**, on the 10 short cases, pstack's overhead fell a median 15% (−20% to +22%). The A/A
  test put per-case overhead noise at −44% to +105%, so only the cross-case median means anything.
- **Cost per run** is about the same on short cases and lower on resume (−48%, −13%) and long-billing-bugs
  (−20%). The marathon costs 3× as much: $10.76 against $3.61.
- **The one failure** missed `tax_exempt` on one route of the billing bugs. The unchanged A/A arm in Phase 0
  and the no-plugin arm here missed bugs in this case too, so it reflects the case's difficulty.

## What the results show

1. **Only the marathon clears the noise.** Its range (47k–79k) doesn't overlap pstack's (157k–191k), and all
   33 check lines passed in every run, so no constraint was lost across the three parts. The other gains are
   real at the median, but single-case ranges overlap.
2. **On long tasks, pstack adds almost nothing above Claude Code.** No plugin peaks at 86k, 135k and 156k on
   the long and marathon cases, close to or above pstack. Their context is the model reading code, not
   pstack's own text. SuperPoteto peaks below the no-plugin floor on all three, so the context rules cut
   reading the model would do anyway. Median Bash and tool output on the long cases fell 15%
   (147k to 125k characters). On the marathon it fell 69% (180k to 56k).
3. **Short tasks can't reach the −40% target.** Claude Code alone is 19k–25k of a 25k–39k peak and passes
   all 30 short runs. Short cases can only show plugin overhead. Phase 1 cut that by about 15%; the rest is
   poteto-mode's own text, which is Phase 2's job.
4. **The agent delegates only when parts are independent.** On the two long cases it chose to work inline
   ("the codebase is about 2,000 lines"), and it split the marathon into its three parts. That is the rule
   working as written, and it is why the long cases moved less.
5. **The marathon's small main chat costs 3×.** Each part's subagent runs at the highest effort level and
   re-reads the code it needs. The trade was accepted on 12 December 2026: in real sessions that reach 500k,
   a small main chat should avoid lossy compaction. Phase 3 measures whether it does.

## Deferred

- **Handoff hooks** (`PreCompact`, `SessionStart`): no eval case compacts, so their benefit can't be measured
  yet. Phase 3 lowers the auto-compact threshold to test them.
- **Caps for interrogate, swarm and arena**: no eval exercises those skills.

## Rerun

```sh
python3 evals/run_eval.py --arm superpoteto --tag short --runs 3 --max-cost-usd 40 --concurrency 3
python3 evals/run_eval.py --arm superpoteto --tag resume --runs 3 --max-cost-usd 25 --concurrency 3
python3 evals/run_eval.py --arm superpoteto --tag long --runs 3 --max-cost-usd 40 --concurrency 3
python3 evals/run_eval.py --arm superpoteto --tag marathon --runs 3 --max-cost-usd 45 --concurrency 3
python3 evals/run_eval.py --arm bare --tag short --runs 3 --max-cost-usd 25 --concurrency 3   # and long, marathon
python3 evals/baseline.py promote evals/results/<each superpoteto run>/results.json --out evals/baselines/<date>-superpoteto.json
python3 evals/baseline.py compare evals/baselines/2026-12-11-pstack.json evals/baselines/<date>-superpoteto.json \
  --floor evals/baselines/<date>-bare.json
```
