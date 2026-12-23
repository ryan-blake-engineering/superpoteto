# What we found on GLM-5.3-Flash (23 December 2026)

GLM-5.3-Flash was the first open model SuperPoteto was tested on. This page gathers the results and adds the
last round, a new three-ticket case.

**Result.** Mixed. SuperPoteto beat pstack on the hard gauntlet and the trap cases. On the new case it passed
3 of 12 runs and pstack 8 of 12. That gap is not reliable (p = 0.10), but it leans to pstack. A general lead over
pstack on this model is not shown.

## The main cases

| Case | No plugin | pstack | SuperPoteto |
|---|---|---|---|
| Hard gauntlet | 0 of 6 | 0 of 6 | 8 of 12 |
| Five trap cases | 19 of 30 | 19 of 30 | 30 of 30 |
| `blind-readers-brewery` | 0 of 6 | 3 of 6 | 13 of 18 |
| `blind-sibling-loyalty` | 0 of 6 | 0 of 6 | 6 of 6 |
| `blind-contract-fleet` | 6 of 6 | 5 of 6 | 6 of 6 |
| `blind-consumer-parcels` | 5 of 6 | 6 of 6 | 6 of 6 |
| City parking (new) | 3 of 12 | 8 of 12 | 3 of 12 |

All but the last row are from the [second sweep](./delegated-sweep-results.md) round and the [round before it](./small-model-rules-results.md).

## The city parking case

A release of three tickets in a parking system: duplicate notices, grace minutes and permits. It was written by
agents that had not seen the skills, the results or the other cases. This model passed none of the full version,
so the case was shortened once. The tickets to keep were chosen from runs with no plugin only. The case is not in the repository yet.

| Arm | Pass | Median time | Median turns |
|---|---|---|---|
| No plugin | 3 of 12 | 13.6 min | 125 |
| pstack | 8 of 12 | 21.0 min | 115 |
| SuperPoteto | 3 of 12 | 20.1 min | 142.5 |

- **No gap is reliable** (Fisher's exact test, two-sided). SuperPoteto against pstack gives p = 0.10, pstack
  against no plugin p = 0.10, and SuperPoteto against no plugin p = 1.0.
- **One check decides it.** Handhelds work offline from a list of cars that may park, and the docs say whatever
  a zone allows has to be in that list already. All 9 SuperPoteto failures, all 4 pstack failures and 8 of the 9
  with no plugin left the new grace minutes out of it.
- **The second sweep did not help here.** All 12 SuperPoteto runs did one, and it missed this fault in the 9
  that failed.

## Caveats

- The new result rests almost entirely on one mistake in one case.
- One SuperPoteto run and one pstack run did some of their work on DeepSeek V4.1 Flash, because of a gap in the
  test settings. Without them the count is 3 of 11 against 7 of 11 (p = 0.20).
- The larger GLM-5.3 took part in five SuperPoteto runs and one pstack run.
- The rules, the number of runs and the test were fixed before the first run. No run was replaced.
- No costs are given, because the harness prices every model at Anthropic rates.
