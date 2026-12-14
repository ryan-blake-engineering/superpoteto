# context-mode beside SuperPoteto (14 December 2026)

[context-mode](https://github.com/mksglu/context-mode) is a Claude Code plugin that keeps large tool output out of
the conversation. Its PostToolUse hook cuts any tool result over 4 KB down to the parts that match the call's
description and indexes the rest. The agent can get the rest back with `ctx_search`. Its PreToolUse hook
blocks a full `Read` or a one-file `cat` over 16 KB and names a `ctx_execute` call to use instead. The question was
whether to recommend it beside SuperPoteto, judged on pass rate first, then cost, time and context.

**Verdict: not recommended.** It passed 66 of 69 runs against SuperPoteto alone's 69 of 69, and it cost more
on 17 of 20 cases. It works as designed, but on these tasks it mostly duplicates SuperPoteto's own context
budget.

Pins: context-mode 2.2.20 (`f9dbfa14`, checksums verified), SuperPoteto at `2c3fa2c` skill text, Claude Code
2.1.345, `claude-opus-5-5`. The control runs are the 13 December SuperPoteto runs at the same skill text. Claude
Burst was in base-url mode for the control and switched off for this arm. Neither arm's runs reached Burst's
300k compaction threshold, so it did not change what they measured.

## Results

| Suite | Runs | SuperPoteto alone | With context-mode | Cost change |
| --- | --- | --- | --- | --- |
| 10 short tasks | 30 | 30/30, $9.04 | 30/30, $9.83 | +9% |
| 5 trap cases incl. audit | 15 | 15/15, $10.38 | 15/15, $12.16 | +17% |
| 2 long cases | 6 | 6/6, $18.23 | 5/6, $19.76 | +8% |
| 2 held-out cases | 6 | 6/6, $21.76 | 6/6, $21.55 | −1% |
| Hard gauntlet | 12 | 12/12, $29.31 | 10/12, $31.05 | +6% |
| **All** | **69** | **69/69, $88.72** | **66/69, $94.35** | **+6%** |

- **Pass rate: 3 more failures, not significant** (one-sided Fisher exact p = 0.12). The two gauntlet failures
  missed the month-end script that parses invoice numbers. pstack missed this trap once on 12 December. Both
  runs searched for consumers with `INV-` and `\d{6}`, which don't match the script's
  `(?P<prefix>INV|CN)-(?P<sequence>\d{6})`, and neither opened it. No cut hid the script from them. The long
  failure passed every code check, but the panel of three AI judges failed its final report 2–1.
- **Cost rose on 17 of 20 cases and time on 19 of 20.** By case, cost ran from −8% to +23% and median time
  from −8% to +55%. The
  main thread made 24% more tool calls: 2,260 against 1,822.
- **Tool output fell 6%:** 4.0 MB against 4.3 MB. Median peak context was within a few percent by case, and
  no run in either arm compacted.
- **It paid off once.** On held-out-clinic, the heaviest task (184k peak context), it cut peak context 10% and
  cost 8%.

## It works as designed

The traces show every part running. The MCP server connected and the agent called `ctx_execute` 194 times. The
PostToolUse hook cut 275 results, about 1.6 MB. The session-start hook gave its one-line `ctx_resume` pointer,
which is all version 2.2.20 sends. The eval loads it inside the SuperPoteto plugin (see `--companion` in the
[evals README](../../evals/README.md)). Its tool names are renamed to match, and the cut messages name the right
tools.

## Why it doesn't help here

- **Its blocking hook never fired.** The PreToolUse check blocks only a single-file dump over 16 KB. The agent
  reads several smaller files at once (`cat a.py b.py c.py`), which the check doesn't cover, so it never
  blocked anything across 69 runs.
- **Cut output is seldom fetched back.** After a cut, the agent called `ctx_search` 6 times. About 109 times
  it soon read the same files again another way, and about 159 times it moved on without the cut part.
  The re-reads cost the turns that the cuts saved.
- **Every run cut its own brief.** The first call, `cat TASKS.md && git ls-files`, was over 4 KB in every
  gauntlet run, so it was cut and then read again in full.
- **It overlaps SuperPoteto's context budget.** SuperPoteto already sends long output to a file, reads its tail
  and greps the log. When the agent follows that rule, there is little left for context-mode to cut.
  context-mode's published gains come from outputs of hundreds of KB; outputs here are 4–10 KB.
- **It cut SuperPoteto's own guidance.** 27 cuts hit principle and playbook files that `poteto-mode` says to
  read in full. In the evals the agent reads them with `cat`. In everyday use they likely load through the Skill
  tool, which context-mode doesn't hook, so this is partly an eval artifact.

## Other caveats for anyone installing it

- **RTK** rewrites Bash commands in a PreToolUse hook too. Both hooks act on the same calls. The evals load
  neither the user's own hooks nor RTK, so this pairing is untested.
- **Privacy.** context-mode stores the full, uncut output in a local SQLite index under `~/.context-mode`,
  including any secrets a command prints.
- **Licence and runtime.** Elastic License 2.0; Node 24.15 or later.

## What could change the verdict

- A fairer test would run SuperPoteto with its context-budget rules removed, with and without context-mode
  (about $100). That shows whether context-mode can replace the prose rules rather than stack on them.
- Tasks with much larger outputs, such as big logs, JSON dumps or web pages, are where context-mode claims
  its savings. None of the current cases produce them.

## Rerun

```sh
CM=<path to a context-mode checkout>/plugins/claude-code
python3 evals/run_eval.py --arm superpoteto --companion "$CM" --tag short --runs 3 --concurrency 3 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --companion "$CM" --case 'trap-*' --runs 3 --concurrency 3 --max-cost-usd 20
python3 evals/run_eval.py --arm superpoteto --companion "$CM" --case 'long-*' --runs 3 --concurrency 3 --max-cost-usd 40
python3 evals/run_eval.py --arm superpoteto --companion "$CM" --case 'heldout-*' --runs 3 --concurrency 3 --max-cost-usd 40
python3 evals/run_eval.py --arm superpoteto --companion "$CM" --case hard-gauntlet --runs 12 --concurrency 3 --max-cost-usd 45
```
