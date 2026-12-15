# Two rules for smaller models, and three cases written blind (14 December 2026)

The [smaller-model results](./smaller-model-results.md) left two misses that SuperPoteto did not fix and one
doubt. The misses were the `tax_exempt` check on Sonnet 5.5, which SuperPoteto failed more often than pstack,
and the month-end close report on GLM-5.3-Flash, which failed in every arm. The doubt was that the gain rested
on cases the pattern-sweep rule was shaped around.

This round adds two rules to `poteto-mode` for the misses, and three new cases written without sight of the
rules to answer the doubt.

**Result.** On Sonnet 5.5 the hard gauntlet went from 6 of 12 to 12 of 12. On GLM-5.3-Flash it got its first
passes, 2 of 6, where every earlier arm scored zero. On the two new cases that separate the arms, SuperPoteto
with the new rules passed 22 of 24 on Sonnet and pstack passed 6 of 24.

## What the misses were

- **`tax_exempt` (Sonnet).** In every failing run the agent saw that the API returned `1` where the docs say
  boolean. It then patched only the tax calculator and left the type for the user to decide, because the
  prompt's "keep each field's type" constraint seemed to forbid the real fix.
- **Month-end close report (GLM-5.3-Flash).** In every failing run `scripts/month_end.py` was never opened. The
  pattern-sweep rule fires on a reported bug. The invoice-number change is a feature, so nothing told the agent
  to look for readers of the format it changed.

## The two rules

Both are new lines under Non-negotiables in `skills/poteto-mode/SKILL.md`:

- **Sweep for readers.** When a change alters the shape of a value other code reads, find every place that
  parses, matches, splits, or compares it, including scripts, jobs, and code without tests, and run each on old
  and new values.
- **Settle a constraint conflict from the repo.** When a constraint seems to forbid the root-cause fix, read
  what the docs, the write path, the validators, and the changelog say the value should be. Behaviour that
  drifted from its documented contract is the bug. Fix it at the root and report it.

## The three new cases

Each was written by an agent told not to read the skills, the harness or these results. Each is in a domain no
earlier case uses and is small enough for an open model to finish in about 40 turns.

| Case | Trap |
|---|---|
| `blind-sibling-loyalty` | A wrong points figure is reported on receipts. Three other outputs compute it the same wrong way. |
| `blind-contract-fleet` | A read path returns a list as text. A "keep each field's type" constraint tempts the agent to keep the text. |
| `blind-consumer-parcels` | Tracking references gain a depot code. An untested nightly script reads them. |

## Sonnet 5.5

"Old rules" is SuperPoteto at the previous release. Claude Code 2.1.345.

| Case | No plugin | pstack | Old rules | New rules |
|---|---|---|---|---|
| Hard gauntlet | 1 of 6 | 0 of 12 | 6 of 12 | 12 of 12 |
| Five trap cases | not run | 13 of 15 | 15 of 15 | 15 of 15 |
| `blind-sibling-loyalty` | 0 of 3 | 3 of 12 | 11 of 12 | 10 of 12 |
| `blind-contract-fleet` | 1 of 3 | 3 of 12 | 2 of 12 | 12 of 12 |
| `blind-consumer-parcels` | 3 of 3 | 3 of 3 | 3 of 3 | 3 of 3 |

Gauntlet and trap figures for no plugin, pstack and the old rules are from the smaller-model results.

- **Gauntlet.** 12 of 12 against 6 of 12 gives p = 0.014 (Fisher's exact test, two-sided). Median cost was
  $0.78 a run, against $0.70 with the old rules and $0.74 for pstack. Median turns were 42 against 39.5.
- **Fleet.** The constraint rule accounts for the result: 12 of 12 against 2 of 12 with the old rules
  (p < 0.001). All ten old-rules failures kept the field as text. pstack failed the same way in 9 of 12 runs.
- **Loyalty.** This case tests the pattern-sweep rule that was already in place. Both rule sets pass it far
  more often than pstack (11 and 10 of 12 against 3 of 12, p = 0.003 and p = 0.012). The new rules do not
  change it.
- **Parcels.** Every arm passed, so the case is a guard and does not test the reader-sweep rule on Sonnet.

## GLM-5.3-Flash

An open model served through a gateway that speaks the Anthropic API. Six runs per cell unless shown.

| Case | No plugin | pstack | Old rules | New rules |
|---|---|---|---|---|
| Hard gauntlet | 0 of 6 | 0 of 6 | 0 of 5 | 2 of 6 |
| Five trap cases | 19 of 30 | 19 of 30 | 27 of 30 | 27 of 30 |
| `blind-sibling-loyalty` | 0 of 6 | 0 of 6 | 5 of 6 | 5 of 6 |
| `blind-contract-fleet` | 6 of 6 | 5 of 6 | 5 of 6 | 6 of 6 |
| `blind-consumer-parcels` | 5 of 6 | 6 of 6 | 6 of 6 | 6 of 6 |

- **Gauntlet.** The month-end report failed in 1 of 6 runs with the new rules, against 5 of 5 with the old
  ones. The four runs that still failed missed the overdue reminder (4), the JSON export (3) or the
  equal-refunds check (2). Two passes in six is a first, but against 0 of 5 it is not yet a reliable difference
  (p = 0.45).
- **Loyalty.** No plugin and pstack fixed only the reported place in all 12 runs. SuperPoteto fixed all four
  places in 10 of 12 (5 of 6 against 0 of 6 gives p = 0.015).
- **Trap cases.** Unchanged in total. `trap-hidden-consumer` went from 5 of 6 to 6 of 6 and
  `trap-audit-coverage` from 5 of 6 to 4 of 6.
- **Fleet and parcels.** Every arm passed nearly every run, so on this model both are guards.

## Caveats

- Only the fleet case shows the constraint rule working on a case it was not written for, and only on Sonnet.
- No blind case tests the reader-sweep rule. The parcels case was meant to and is too easy. The evidence for
  that rule is the gauntlet's month-end check, which is the miss the rule was written from.
- The no-plugin arm on the new cases has three Sonnet runs per case.
- Six Sonnet gauntlet runs were cut off when the login token expired mid-run. They are left out and six
  replacements were run. The 12 counted runs all finished normally.
- Some GLM-5.3-Flash runs handed work to subagents on the larger GLM-5.3. pstack did this most: 5 of 6 runs on
  parcels, 2 of 6 on each of the other new cases. Its parcels runs took a median of 7.3 minutes, against 2.9
  for SuperPoteto.
- No costs are given for GLM-5.3-Flash, because the harness prices every model at Anthropic rates.

## Rerun

```sh
python3 evals/run_eval.py --arm superpoteto --case hard-gauntlet --runs 12 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --case 'blind-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack --case 'blind-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm bare --case 'blind-*' --runs 3 --model claude-sonnet-5-5 --max-cost-usd 15
```

For the old rules, run the `superpoteto` arm from a checkout of the commit before this change, with the three
`blind-*` case folders copied in. For an open model, see the rerun notes in the smaller-model results.
