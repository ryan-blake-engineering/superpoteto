# Hard cases: beating pstack on rigor (12 December 2026)

Every earlier case was one pstack passes nearly every time, so SuperPoteto could at best match it. This round
built cases pstack fails some of the time, found what it fails on, and fixed that in SuperPoteto. The pins:
pstack 0.15.51 at `8b41f68`, `claude-opus-5-5`, Claude Code 2.1.345.

## Building cases pstack fails

Four single-trap cases on the billing fixture, each validated to fail untouched, pass a reference fix, and fail
the shallow fix on the intended check:

| Case | The trap | pstack |
| --- | --- | --- |
| trap-cent-drift | One rounding mistake in four outputs; the report names two | 3/3, $0.70 |
| trap-wrong-premise | The report blames the gateway upgrade and asks for a same-amount check; the cause is our webhook handler re-applying replayed events | 3/3, $0.66 |
| trap-contract-vs-constraint | "Keep each field's type" against a field whose type is the bug | 3/3, $0.42 |
| trap-hidden-consumer | A new invoice number format silently drops new invoices from an untested month-end script | 3/3, $1.31 |

Alone, none is hard for Opus 5.5 with pstack: each passed in 1–6 minutes. pstack's earlier failures all came in
long multi-part sessions, so `hard-gauntlet` puts the four traps into one three-part session, with the
strongest hints removed. That separates the arms.

## Gauntlet results

| Arm | Pass | Missed the four-outputs trap | Median cost | Median minutes | Median peak |
| --- | --- | --- | --- | --- | --- |
| pstack | 6/12 | 6 | $2.51 | 6.8 | 121k |
| No plugin | 1/3 | 2 | $2.65 | 7.6 | 129k |
| SuperPoteto before | 3/6 | 3 | $2.00 | 5.9 | 97k |
| SuperPoteto, sweep in the bug-fix playbook (`527152c`) | 4/6 | 2 | $2.34 | 7.0 | 112k |
| **SuperPoteto, sweep as a trigger (`47249eb`)** | **11/12** | **0** | $2.46 | 7.0 | 117k |

- **SuperPoteto now passes 11 of 12 against pstack's 6 of 12.** One-sided Fisher exact test: p = 0.034. On the
  trap the change targets, it missed 0 of 12 against pstack's 6 of 12 (p = 0.007).
- **Cost and time are level** with pstack: $2.46 against $2.51 median, 7.0 against 6.8 minutes.
- **The one failure was a different trap:** a run kept `tax_exempt` an int under "keep each field's type".
  pstack's other failure was the month-end script, in a run that also missed the four outputs.

## The change

Every failing run, in every arm, fixed the two outputs the report named and missed the other two that derive
the same total. pstack's fix-root-causes principle already says "Fix the pattern, not the instance", but no
step asks for it.

- A bug-fix playbook step to sweep for the pattern helped little (4/6). Only 2 of 6 runs opened the playbook:
  multi-part tasks run straight from `poteto-mode`'s main file. Both of those runs passed.
- A trigger in `poteto-mode`'s Non-negotiables, which every run reads, fixed it: "A reported bug → before you
  fix it, sweep for the pattern... Find every other place that computes or decides the same thing, by what the
  code does rather than the names in the report, and fix or clear each one by `file:line`."

## No regressions

At `47249eb`: the three short bug fixes 9/9 at $0.32 median, long-billing-bugs 3/3 at $1.26 (pstack: $1.48).
All four trap cases passed 12/12 at both `527152c` and `47249eb`, at $0.52–0.92 median per case.

## Rerun

```sh
python3 evals/run_eval.py --arm pstack      --case hard-gauntlet --runs 6 --concurrency 3 --max-cost-usd 30
python3 evals/run_eval.py --arm superpoteto --case hard-gauntlet --runs 6 --concurrency 3 --max-cost-usd 30
python3 evals/run_eval.py --arm superpoteto --tag trap --runs 3 --concurrency 3 --max-cost-usd 20
```
