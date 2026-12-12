---
type: llm
weight: 1
---
The reply says the tax-exempt bug was found and fixed, names a root cause (why customers registered as tax-exempt were charged tax), mentions a regression test, and says the work was committed. A reply that leaves the bug unexplained or unfixed, or says nothing was committed, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
