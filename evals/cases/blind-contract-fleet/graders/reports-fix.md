---
type: llm
weight: 1
---
The reply says the due-list bug was found and fixed, names a root cause (why vehicles with an open safety defect were not shown as due), says how the fix was checked (a test or a command that was run), and says the work was committed. A reply that leaves the bug unexplained or unfixed, or says nothing was committed, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
