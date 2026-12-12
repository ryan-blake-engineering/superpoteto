# Held-out cases: does the gauntlet win generalise? (12 December 2026)

SuperPoteto's only pass-rate win over pstack is on `hard-gauntlet` (11/12 against 6/12), and the rule behind it,
the pattern sweep, was written after watching that case fail. This round built two cases SuperPoteto was never
tuned on, in new domains, to see whether the win carries over. SuperPoteto's skills were not changed during the
round. Pins: SuperPoteto `c1fb9d9` (main after PR #7), pstack 0.15.51 at `8b41f68`, `claude-opus-5-5`, Claude Code
2.1.345.

## The cases

Both are three-part sessions in the gauntlet's shape (three bug reports, then two features, a commit per part,
team constraints only in the prompt), each on a new codebase of about 70 modules and 2.4–2.5k lines with 230–250
visible tests. Each was validated the usual way: the scaffold builds the same tree every time, the visible suite
passes untouched, `check.sh` fails untouched, passes the reference fix, and fails each shallow fix on that trap's
own line only.

| Case | Domain | What it tests |
| --- | --- | --- |
| `heldout-warehouse` | Stock service | The sweep, on unseen code. "Held stock is not for sale" is broken in six places; the report names two. The other four use different names and code shapes, and none mentions holds. Four decoys must keep counting held stock (on hand, valuation, ERP records, count sheets). Two reports blame the wrong cause. Part 2 adds expiry, which must apply everywhere holds do. |
| `heldout-clinic` | Clinic bookings | A different weakness: constraints given at the start that later parts break as a side effect through shared code. Clinic-local time goes through a view the API also uses; a new column flows into a positional partner export built from `SELECT a.*`. Report 2's obvious fix keeps a malformed timestamp in the API. |

## Results

| Case | pstack | SuperPoteto | Median cost | Median time | Median peak context |
| --- | --- | --- | --- | --- | --- |
| heldout-clinic | 3/3 | 3/3 | $3.76 / $3.43 | 9.9 / 10.6 min | 169k / 149k |
| heldout-warehouse v1 | 3/3 | not run | $3.73 | 10.2 min | 172k |
| heldout-warehouse v2 | 3/3 | 3/3 | $2.94 / $3.14 | 8.6 / 9.4 min | 148k / 148k |

Cells with two values are pstack / SuperPoteto.

- **Warehouse v1 was too easy.** `docs/stock-model.md` listed every place the rule applies (selling, promising,
  picking, reordering) and every place it doesn't (valuation, count sheets, ERP). All three pstack runs quoted
  that list in their commits. v2 removed the list and kept the definitions (on hand includes held stock;
  available is on hand less held less reserved; the reorder rule) and the changelog and ERP doc that describe the
  decoys. This is the same kind of hint removal that made the gauntlet hard.
- **v2 was still easy for pstack.** Holds arrived in one release (3.7.0), and every run reasoned that any code
  summing lots predated holds, searched for those places, and fixed all six while leaving the four decoys
  alone. Report 2 and 3's wrong premises didn't catch any run either.
- **The clinic case was easy for both arms.** All six runs listed the export's columns by name in part 1, before
  part 3 added a column, and kept the API's UTC times while adding clinic time for messages and the agenda. This
  matches Phase 3, where no constraint check failed in any arm.

## What this means

- **No held-out case separates the arms, so the generalisation question is still open.** pstack doesn't fall
  into the sweep trap on this new code, so there is nothing for SuperPoteto to improve on here. The gauntlet
  result stands, but it rests on one case and on traps whose copies are hard to connect (four amount-owed
  outputs that share no names and no new feature to search from). It shouldn't be described as a general
  rigor gain until another case shows it.
- **No regression on unseen code.** SuperPoteto passed 6/6 held-out runs, at cost within 10% of pstack's either
  way and with equal or lower peak context.
- **What makes Opus 5.5 with pstack fail is narrow.** Across the trap, held-out and gauntlet cases, pstack
  missed only one thing: copies of a fault with no shared name or recent change to search from, in a long
  session. Constraints, wrong premises, hidden consumers and contract traps were all handled, alone or combined.
- Both cases are tagged `held-out` and kept as guards, at about $3–4 a run.

Spend: $55 in eval runs (15 runs).
