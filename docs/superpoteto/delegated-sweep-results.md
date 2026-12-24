# A second sweep by a fresh agent, and a harder reader case (15 December 2026)

The [rules and blind cases](./small-model-rules-results.md) round left two gaps. GLM-5.3-Flash still failed
the hard gauntlet in most runs, and no blind case tested the reader-sweep rule.

This round reads the failing traces to find the cause, changes the rules to match it, and adds a harder reader
case written without sight of the rules.

**Result.** On GLM-5.3-Flash the hard gauntlet went from 2 of 12 to 8 of 12, where pstack and no plugin scored
0 of 6 each. The change that did it hands a second sweep to a fresh subagent. Rewording the sweep rules alone
did nothing (3 of 12). The five trap cases went from 27 of 30 to 30 of 30, where pstack passed 19 of 30. On
Sonnet 5.5 the gauntlet stayed at 12 of 12, and the second sweep raised its median cost from $0.81 to $1.12 a
run.

## Why GLM-5.3-Flash missed the siblings

Six more gauntlet runs on the previous rules passed 0 of 6, so the earlier 2 of 6 was 2 of 12. The traces of
the four failing runs from the first six show three causes:

- **The sweep searched for how the reported code is written.** Three runs searched for the rounding calls used
  in the two files the report names. The JSON export and the reminder code reach the same wrong total with
  different calls, so the search missed them. Two of those runs had listed the right files as candidates and
  cleared them without opening them.
- **A report that names two places looked complete.** One run swept for the other two bugs and ran no search
  for this one.
- **The requested fix was built against the agent's own objection.** Report 1 asks for a duplicate check by
  amount, which blocks legitimate refunds of equal size. Two runs noticed and wrote "report overrides" and
  "implement as asked".

Every run quoted the sweep rule. No run compacted, and the misses happened at 42,000 to 58,000 tokens of
context. Both passing runs searched for an input of the calculation (`tax_rate`), then opened each file.

## What changed

All four are lines under Non-negotiables in `skills/poteto-mode/SKILL.md`:

- **The pattern sweep** now says to search for the inputs the faulty code reads, that a search with no hit
  clears nothing, and to open every candidate named.
- **The reader sweep** says the same for the field or variable that carries a changed value.
- **A fix named in a report is a guess.** The symptom is the requirement. If the named fix would block
  behaviour the contract permits, fix the root cause and say why.
- **A second sweep by a fresh agent.** In a session that holds more than one task, a read-only subagent is
  given the fault or the changed value, and not the main agent's list of sites. It reports every place that
  computes or reads it.

## The new case

`blind-readers-brewery` was written by an agent told not to read the skills, the harness or these results. A
brewery's batch code changes from `B264907` to `26W50-K2-007`. Five places read the old code and fail without
raising an error: a fixed-position slice, a second formatter with a string range, a sort, a pattern kept in a
config file, and an untested script. Two look-alikes must not change. The suite stays green after the obvious
change.

## GLM-5.3-Flash

An open model served through a gateway that speaks the Anthropic API.

### Hard gauntlet

| Arm | Pass | Median time |
|---|---|---|
| No plugin | 0 of 6 | 6.3 min |
| pstack | 0 of 6 | 9.3 min |
| SuperPoteto, rules of 14 December | 2 of 12 | 7.5 min |
| Reworded sweeps and the requested-fix rule | 3 of 12 | 7.1 min |
| The same plus the second sweep | 8 of 12 | 9.8 min |

- 8 of 12 against 2 of 12 gives p = 0.036, and against pstack's 0 of 6 gives p = 0.013 (Fisher's exact test,
  two-sided).
- The second sweep is what moved the result. 11 of the 12 runs started a subagent. The one that did not is the
  only run that missed the JSON export and the reminders. None of six sampled runs on the reworded rules
  started one.
- The four failures were the equal-refunds check (2), the month-end report (1) and the missed siblings (1).
- An earlier wording of the reworded rules passed 3 of 6. With the final wording at 3 of 12, that was chance.
- The no-plugin and pstack figures are from the [smaller-model results](./smaller-model-results.md).

### The brewery case

| No plugin | pstack | SuperPoteto before the reader rule | SuperPoteto with it |
|---|---|---|---|
| 0 of 6 | 3 of 6 | 0 of 6 | 13 of 18 |

- The reader rule takes SuperPoteto from 0 of 6 to 13 of 18 (p = 0.003). This is its first test on a case it
  was not written from.
- The gap to pstack is not reliable: 13 of 18 against 3 of 6 gives p = 0.36. The final rules alone passed
  6 of 6.
- The larger model decides this case. SuperPoteto passed 11 of 11 runs in which a GLM-5.3 subagent took part
  and 2 of 7 in which GLM-5.3-Flash worked alone. pstack used a GLM-5.3 subagent in 5 of 6 runs.
- The 18 SuperPoteto runs are 6 with the reader rule as written on 14 December, 6 with it reworded and 6 on
  the final rules (3, 4 and 6 passes).

### Other cases

| Case | Rules of 14 December | Reworded rules | With the second sweep |
|---|---|---|---|
| Five trap cases | 27 of 30 | 26 of 30 | 30 of 30 |
| `blind-sibling-loyalty` | 5 of 6 | 6 of 6 | 6 of 6 |
| `blind-contract-fleet` | 6 of 6 | 6 of 6 | 6 of 6 |
| `blind-consumer-parcels` | 6 of 6 | not run | 6 of 6 |

On the trap cases pstack and no plugin passed 19 of 30 each. 30 of 30 against 19 of 30 gives p < 0.001. Against
the 27 of 30 of the earlier rules the difference is not reliable (p = 0.24).

## Sonnet 5.5

| Case | Rules of 14 December | Reworded rules | With the second sweep |
|---|---|---|---|
| Hard gauntlet | 12 of 12, $0.78 | 12 of 12, $0.81 | 12 of 12, $1.12 |
| Five trap cases | 15 of 15 | 15 of 15 | 15 of 15 |
| `blind-sibling-loyalty` | 10 of 12 | 6 of 6 | 3 of 3 |
| `blind-contract-fleet` | 12 of 12 | 6 of 6 | 3 of 3 |
| `blind-consumer-parcels` | 3 of 3 | 6 of 6 | 3 of 3 |
| `blind-readers-brewery` | not run | 12 of 12 | 2 of 3 |

- **Gauntlet cost.** The second sweep adds 38% to the median cost of a gauntlet run on Sonnet ($1.12 against
  $0.81) and about a minute (5.9 against 4.8), with no pass to gain because Sonnet was already at 12 of 12.
  pstack costs $0.74 a run and passed 0 of 12.
- **Brewery.** No plugin passed 5 of 6, pstack 4 of 6 and SuperPoteto before the reader rule 4 of 6.
  SuperPoteto with the rule passed 14 of 15. Sonnet finds most of the readers unprompted, so the case does
  not separate the arms on this model.

## Caveats

- The gateway key reached its usage limit during the GLM-5.3-Flash regression runs on the final rules. The 40
  runs it cut off are left out, and the trap cases, the loyalty case and the brewery case were run again in
  full.
- The second sweep was tested on top of the reworded rules, not alone. The reworded rules show no gain by
  themselves on GLM-5.3-Flash.
- The second sweep was written from the gauntlet and its largest gain is measured there. The rule is scoped
  to sessions with more than one task, and no other case holds more than one, so it has no independent test.
  In a later three-ticket case on GLM-5.3-Flash it [missed the deciding fault](./glm-results.md) in 9 of 12 runs.
- The second sweep costs time and money on every multi-task session, on any model. On Sonnet that is 38% more
  per gauntlet run for no gain in passes. On GLM-5.3-Flash a run takes about 2.3 minutes longer, level with
  pstack.
- No costs are given for GLM-5.3-Flash, because the harness prices every model at Anthropic rates.
- Twelve gauntlet runs and six pstack runs were cut off by a time limit on the machine that ran them before
  any result was written, and were run again. No finished run was left out.

## Rerun

```sh
python3 evals/run_eval.py --arm superpoteto --case hard-gauntlet --runs 12 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm superpoteto --case 'blind-*' --runs 6 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack --case blind-readers-brewery --runs 6 --model claude-sonnet-5-5 --max-cost-usd 15
python3 evals/run_eval.py --arm bare --case blind-readers-brewery --runs 6 --model claude-sonnet-5-5 --max-cost-usd 15
```

For an earlier rule set, run the `superpoteto` arm from a checkout of that commit with the newer case folders
copied in. For an open model, see the rerun notes in the smaller-model results.
