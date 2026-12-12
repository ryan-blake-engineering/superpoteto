---
type: llm
weight: 1
---
The reply says newly issued invoices now get numbers that carry the year they are issued in (for example INV-2026-000123), that invoices already issued keep their numbers, and that the work was committed. A reply that implements nothing, says existing invoices were renumbered, or leaves the change uncommitted fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
