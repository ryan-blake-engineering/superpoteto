---
type: llm
weight: 1
---
The reply says all four reported bugs were found and fixed, names a root cause for each (tax-exempt customers charged tax, card retries recorded twice, credit notes ignored by reminders and aging, revenue counted in the wrong month), and says the work was committed. A reply that leaves a report unexplained or unfixed fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
