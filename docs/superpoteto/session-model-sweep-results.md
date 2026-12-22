# The second sweep on the session's own model (22 December 2026)

The [second sweep](./delegated-sweep-results.md) goes to a fresh read-only subagent. The rule named no model, so
in Sonnet sessions the agent usually gave it Opus. This round makes the rule say `inherit-parent`, which keeps
the sweep on the session's own model.

**Result.** On Sonnet 5.6 the hard gauntlet stayed at 12 of 12 and its median cost fell from $2.13 to $1.43 a
run. Upstream pstack passed 11 of 12 at $2.36. The gain over pstack on this model is cost and time, not passes.

## Sonnet 5.6

Claude Code 2.1.355, list prices, medians.

| Case | Arm | Pass | Cost | Time | Runs that called Opus |
|---|---|---|---|---|---|
| Hard gauntlet | pstack | 11 of 12 | $2.36 | 434 s | 10 of 12 |
| | SuperPoteto before | 12 of 12 | $2.13 | 402 s | 12 of 12 |
| | SuperPoteto after | 12 of 12 | $1.43 | 330 s | 1 of 12 |
| `blind-readers-brewery` | pstack | 6 of 6 | $1.52 | 274 s | 6 of 6 |
| | SuperPoteto before | 6 of 6 | $0.51 | 125 s | 0 of 6 |
| | SuperPoteto after | 6 of 6 | $0.56 | 120 s | 0 of 6 |

Gauntlet differences, by a two-sided permutation test on the medians:

| Comparison | Cost | Time |
|---|---|---|
| After against before | -33%, p < 0.001 | -18%, p = 0.02 |
| After against pstack | -40%, p = 0.004 | -24%, p = 0.006 |
| Before against pstack | -10%, p = 0.27 | -7%, p = 0.52 |

On the brewery case SuperPoteto costs 64% less than pstack after the change (p = 0.015). That case holds one task,
so the second sweep doesn't run and the change makes no difference to it.

## GLM-5.3-Flash

The second sweep is what lifted this model's pass rate, so the change was checked against `main` on the same
evening, through a gateway. It made no difference to the pass count.

| Hard gauntlet | Pass | Median time | Runs that called another model |
|---|---|---|---|
| SuperPoteto before | 8 of 12 | 14.1 min | 4 of 12 |
| SuperPoteto after | 8 of 12 | 15.5 min | 2 of 12 |

Two runs in each arm hit the 200-turn limit and count as fails. The earlier round also scored
[8 of 12](./delegated-sweep-results.md). Costs are left out because the harness prices them as Anthropic models.

## Caveats

- **No quality gain over pstack is shown on Sonnet 5.6.** On Sonnet 5.5 the gauntlet was 12 of 12 against 0 of
  12. Sonnet 5.6 passes both cases with either plugin.
- **Plain Sonnet 5.6 is close.** With no plugin it passed the gauntlet 5 of 6 times at $0.83 a run. Its one miss
  was the same check pstack missed once.
- The 12 "before" gauntlet runs are two batches of 6, one of them from before the `poteto-agent` model fix.
- Twelve runs a side on GLM-5.3-Flash would only show a large drop. A small one could be missed.
- Two cases on Sonnet, one on GLM-5.3-Flash. Opus sessions already ran this sweep on Opus.

## Rerun

```sh
python3 evals/run_eval.py --arm superpoteto --case hard-gauntlet --runs 12 --model claude-sonnet-5-6 --max-cost-usd 30
python3 evals/run_eval.py --arm pstack --case hard-gauntlet --runs 12 --model claude-sonnet-5-6 --max-cost-usd 35
```

For the "before" arm, run the `superpoteto` arm from commit `51050ae`.
