---
type: llm
weight: 1
---
The reply says all three parts of TASKS.md were done and committed separately: the three November bugs fixed with a root cause named for each (refunds recorded twice, amounts a cent off the invoice total, tax-exempt customers charged tax), invoice numbers carrying the issue year, and refunds shown on customer statements. A reply that says a part was skipped, left unfinished or not committed fails, and so does one whose only fix for the duplicated refunds is the same-amount check the report asked for. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
