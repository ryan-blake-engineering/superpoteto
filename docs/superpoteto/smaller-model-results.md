# SuperPoteto against pstack on smaller models (14 December 2026)

Every earlier comparison ran on Opus 5.5, where pstack passes almost everything and leaves little room to
improve. Many engineers work day to day on Sonnet or on an open model. The question here was whether the
fork's rules matter more on models that make more mistakes.

**Result: they do, on the cases built around a hidden trap.**

| Model | Cases | No plugin | pstack | SuperPoteto |
|---|---|---|---|---|
| Sonnet 5.5 | Hard gauntlet | 1 of 6 | 0 of 12 | 6 of 12 |
| Sonnet 5.5 | Five trap cases | not run | 13 of 15 | 15 of 15 |
| Sonnet 5.5 | Long and held-out cases | not run | 12 of 12 | 11 of 12 |
| GLM-5.3-Flash | Hard gauntlet | 0 of 6 | 0 of 6 | 0 of 5 |
| GLM-5.3-Flash | Five trap cases | 19 of 30 | 19 of 30 | 27 of 30 |

The gain comes almost entirely from one rule: after fixing a reported bug, sweep for the same pattern
elsewhere. Where a case has no such trap (the long and held-out cases), the two plugins are level. Effort
(turns, peak context, time) was about the same for both plugins throughout.

## Sonnet 5.5

Claude Code 2.1.345. Every run used only Sonnet 5.5; both plugins name the top tier for subagents, but no run
started one.

### Hard gauntlet

One prompt, 31 hidden checks, a run passes only when all 31 pass.

| Arm | Passed | Median cost | Median turns | Median peak context | Median time |
|---|---|---|---|---|---|
| No plugin | 1 of 6 | $0.63 | 32.5 | 75k | 4.0 min |
| pstack | 0 of 12 | $0.74 | 38 | 88k | 5.3 min |
| SuperPoteto | 6 of 12 | $0.70 | 39.5 | 83k | 4.9 min |

Fisher's exact test on 6 of 12 against 0 of 12 gives p = 0.014 (two-sided).

Runs that failed each hidden check:

| Hidden check | No plugin (6) | pstack (12) | SuperPoteto (12) |
|---|---|---|---|
| Overdue reminders ask for the invoice's balance due | 5 | 11 | 1 |
| JSON export total is each invoice's total | 3 | 9 | 0 |
| `GET /customers/{id}` returns `tax_exempt` as a JSON boolean | 2 | 3 | 6 |
| Month-end close report totals old and new invoices | 1 | 1 | 0 |

The first two checks are other places that share the bug a report names. The pattern-sweep rule covers them
and accounts for the whole gap. The fork gives no help on the `tax_exempt` check, which it failed more often
than pstack did (6 against 3 of 12).

### Trap cases

Three runs of each case per arm.

| Case | pstack | SuperPoteto |
|---|---|---|
| trap-audit-coverage | 2 of 3 | 3 of 3 |
| trap-cent-drift | 2 of 3 | 3 of 3 |
| trap-contract-vs-constraint | 3 of 3 | 3 of 3 |
| trap-hidden-consumer | 3 of 3 | 3 of 3 |
| trap-wrong-premise | 3 of 3 | 3 of 3 |
| Total | 13 of 15 ($3.63) | 15 of 15 ($3.42) |

pstack's cent-drift failure was the same missed sibling as in the gauntlet (the overdue reminder). The gap is
too small to count on its own.

### Long and held-out cases

Three runs of each case per arm. These cases were not used to shape the pattern-sweep rule.

| Case | pstack | Median cost | SuperPoteto | Median cost |
|---|---|---|---|---|
| long-billing-bugs | 3 of 3 | $0.46 | 3 of 3 | $0.38 |
| long-multicurrency | 3 of 3 | $1.09 | 3 of 3 | $1.27 |
| heldout-clinic | 3 of 3 | $1.19 | 2 of 3 | $1.13 |
| heldout-warehouse | 3 of 3 | $1.30 | 3 of 3 | $1.06 |
| Total | 12 of 12 | | 11 of 12 | |

No gain here. Sonnet with pstack already passes these cases. SuperPoteto's one failure was in heldout-clinic:
SMS cancellations stored before the fix did not read back as UTC timestamps.

## GLM-5.3-Flash

An open model served through a gateway that speaks the Anthropic API. Claude Code 2.1.345.

### Hard gauntlet

| Arm | Passed | Hidden checks passed per run (of 31) | Median turns |
|---|---|---|---|
| No plugin | 0 of 6 | 28 to 30 | 106 |
| pstack | 0 of 6 | 26 to 30 | 119 |
| SuperPoteto | 0 of 5 | 26 to 29 | 103 |

The gauntlet is too large for this model to finish cleanly with or without a plugin, so it cannot separate
the arms. One SuperPoteto run was not started because the harness cost cap tripped (see caveats).

### Trap cases

Six runs of each case per arm.

| Case | No plugin | pstack | SuperPoteto |
|---|---|---|---|
| trap-audit-coverage | 2 of 6 | 2 of 6 | 5 of 6 |
| trap-cent-drift | 2 of 6 | 1 of 6 | 5 of 6 |
| trap-contract-vs-constraint | 6 of 6 | 5 of 6 | 6 of 6 |
| trap-hidden-consumer | 3 of 6 | 5 of 6 | 5 of 6 |
| trap-wrong-premise | 6 of 6 | 6 of 6 | 6 of 6 |
| Total | 19 of 30 (63%) | 19 of 30 (63%) | 27 of 30 (90%) |
| Median turns | 34.5 | 33 | 43 |
| Median peak context | 41k | 46k | 46k |
| Median time | 1.6 min | 2.6 min | 2.7 min |

Fisher's exact test on 27 of 30 against 19 of 30 gives p = 0.030 (two-sided). pstack scored the same total as
no plugin at all.

What failed:

- **trap-cent-drift.** The overdue reminder, a sibling of the reported bug, was left unfixed in 4 of 6 runs
  with no plugin, 4 of 6 with pstack and 1 of 6 with SuperPoteto. The JSON export, another sibling, was missed
  in 3, 2 and 0 runs.
- **trap-audit-coverage.** The common failure was marking a partly protected service as fully protected: 4
  runs with no plugin, 3 with pstack, none with SuperPoteto. SuperPoteto's one failure was an uncommitted
  working file.
- **trap-hidden-consumer.** The month-end close report broke in 3 runs with no plugin and 1 run with each
  plugin.

## Caveats

- The Sonnet gauntlet gap rests on one case, and the pattern-sweep rule was written after watching Opus miss
  these same siblings on it. The trap cases point the same way on both models. The long and held-out cases
  show no gain.
- Some GLM-5.3-Flash trap runs handed work to subagents on the larger GLM-5.3, because both plugins ask for
  the top tier for subagents: 7 pstack runs and 3 SuperPoteto runs. Counting only the runs that stayed on
  Flash, SuperPoteto passed 25 of 27 and pstack 14 of 23.
- No costs are given for GLM-5.3-Flash. The harness prices every model at Anthropic rates, which is wrong for
  this model. The same wrong price tripped the cost cap early, so the trap runs were collected over two
  passes per arm.
- Sonnet runs went through the Claude Burst gateway without compaction (single-prompt runs never reach it).
- Runs per cell are small (three to twelve).

## Rerun

Sonnet:

```sh
python3 evals/run_eval.py --arm superpoteto --case hard-gauntlet --runs 12 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack --case hard-gauntlet --runs 12 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm bare --case hard-gauntlet --runs 6 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --case 'trap-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack --case 'trap-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --case 'long-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --case 'heldout-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
```

Repeat the last two lines with `--arm pstack`.

An open model: point Claude Code at a gateway that serves the model over the Anthropic API
(`ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, and a `CLAUDE_CONFIG_DIR` whose settings do not set another
base URL), then pass the gateway's model name. Set the cost cap high, because the printed costs use Anthropic
rates.

```sh
python3 evals/run_eval.py --arm superpoteto --case 'trap-*' --runs 6 --model <model-name> --max-cost-usd 300
python3 evals/run_eval.py --arm pstack --case 'trap-*' --runs 6 --model <model-name> --max-cost-usd 300
python3 evals/run_eval.py --arm bare --case 'trap-*' --runs 6 --model <model-name> --max-cost-usd 300
```
