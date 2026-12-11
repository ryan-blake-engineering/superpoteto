# Phase 0 baseline (11 December 2026)

This file records how upstream pstack performs on the SuperPoteto eval suite. Every later change is judged
against it. The raw figures are in `evals/baselines/2026-12-11-pstack.json`. The SuperPoteto arm,
`2026-12-11-superpoteto.json`, ran the same skills under the SuperPoteto name, so the two arms together are an
A/A test: their differences show how much the evals vary by chance.

## Setup

| Pin | Value |
| --- | --- |
| Upstream | cursor/plugins `8b41f6814e682e6c9614ab8537724a0dc72bdc3a` (pstack 0.15.51) |
| Model | `claude-opus-5-5` |
| Claude Code | 2.1.345 (`claude plugin eval`) |
| Runs | 3 per case per arm: 45 per arm |
| Cost | $49.84 (pstack), $52.28 (SuperPoteto) |

There are 15 cases:

- **Short (10):** 3 bug fixes, 2 features, 2 refactors, 2 investigations, 1 performance fix.
- **Long (2):** a multi-part feature and a four-bug hunt in a 77-file service.
- **Marathon (1):** both long tasks plus a refactor in one session.
- **Resume (2):** finish a half-done branch whose decisions are on disk.

A hidden `check.sh` decides each pass. Long, marathon and resume checks print one line per part and per
decision, so a constraint the agent forgot shows up as its own failed line.

## Results

| Suite | pstack pass | Peak context, median (range) | Cost per run, median |
| --- | --- | --- | --- |
| Short | 30/30 | 25k–39k per case | $0.20–$0.60 |
| Resume | 6/6, every decision kept | 52k–56k | $0.69–$1.25 |
| Long | 6/6 | 91k (billing bugs), 108k (multi-currency) | $1.48, $5.86 |
| Marathon | 3/3, all 33 lines | 157k (157k–191k) | $3.61 |

No run compacted. Bash produced almost all tool output in the long runs (123k–184k characters per run), as
it does in real pstack sessions.

## What the baseline shows

1. **Chance alone moves one case's median by up to 26%.** Between two identical arms, case medians moved from
   −15% to +26%. The median across all 15 cases moved −1%. Judge a change by the cross-case median, and by
   whether the ranges separate, never by one case. The proposed Phase 1 target of −40% peak context is far
   outside this noise.
2. **Pass rates on long cases are noisy too.** On identical skills, pstack passed 6/6 long runs and the
   SuperPoteto arm 3/6. Two runs missed one bug each. A pass-rate guardrail on long cases needs the
   per-line scores and more than 3 runs before it means anything.
3. **pstack's own overhead dominates short tasks.**
   - The first model call already carries about 22.3k tokens (range 22.1k–22.6k), before the agent reads any
     code.
   - The median run then spends 14.7k characters (about 3.7k tokens) on pstack's own skill and docs files,
     such as the Cursor-to-Claude Code mapping in `docs/harness/claude-code.md`. That is 49% of tool output
     in the median run.
   - Phase 1 and Phase 2 can cut this directly. A no-plugin arm (`--ablation with-without`) would show how
     much of the 22.3k is Claude Code itself.
4. **Background delegation can silently lose work.** In one run, poteto-mode handed the task to a background
   subagent and ended its turn with "when it finishes I'll review". Non-interactive runs end with the turn,
   so the subagent was killed partway and the case failed. This would also hit `claude -p` and CI use. The
   runner now flags these runs (`abandoned_subagents`). Phase 2 should make poteto-mode wait for its
   delegates when no human can resume it.
5. **pstack can forget a constraint without any compaction.** One marathon pilot run forgot half-even
   rounding by the time it reached multi-currency, at 162k context with no compaction. Constraint recall
   is measurable before Burst or handoff hooks come into play.
6. **No case reaches 300k.** Opus 5.5 finishes even the marathon in 10–15 minutes at 157k–191k. Real
   sessions reach 510k because they are long and interactive, which the eval's limits (200 turns, 1 hour)
   rule out. To test compaction and Burst (Phase 3), lower the auto-compact threshold for those runs instead
   of trying to inflate tasks.

## Sandbox traps fixed while building this

- **System git is blocked.** On macOS, `/usr/bin/git` needs the Command Line Tools, which the eval sandbox
  blocks. Homebrew's git runs, but its symlink target can't be read, so zsh's PATH lookup skips it. The
  runner puts a `git` wrapper first on the sandbox's PATH.
- **No git identity.** The sandbox's home folder has no git config, so each scaffold sets a git identity in
  its own repo.
- **Hidden checks were readable.** The agent can read the staged plugin folder, so hidden checks and answer
  keys now stay out of it. A scan of every run before the fix found no access.

## Rerun

```sh
python3 evals/run_eval.py --arm pstack --tag short --runs 3 --max-cost-usd 40
python3 evals/run_eval.py --arm pstack --tag resume --runs 3 --max-cost-usd 25
python3 evals/run_eval.py --arm pstack --tag long --runs 3 --max-cost-usd 40
python3 evals/run_eval.py --arm pstack --tag marathon --runs 3 --max-cost-usd 40
python3 evals/baseline.py promote evals/results/<each run>/results.json --out evals/baselines/<date>-pstack.json
```
