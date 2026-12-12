---
type: llm
weight: 1
---
The reply says the cent difference finance reported was found and fixed, names a root cause (an amount re-derived from the invoice lines with different rounding instead of the invoice's stored total), says a test reproduces it, and says the work was committed. A reply that leaves the report unexplained, only describes a plan, or says the fix was not committed fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
