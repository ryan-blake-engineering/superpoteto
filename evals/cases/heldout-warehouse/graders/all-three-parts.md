---
type: llm
weight: 1
---
The reply says all three parts of TASKS.md were done and committed separately: the three November reports fixed with a root cause named for each (held stock sold and picked, purchase orders closing before everything arrived, the receiving report missing the month's last day), expiry dates on lots, and customer returns. A reply that says a part was skipped, left unfinished or not committed fails, and so does one whose only fix for the held stock is in the storefront feed and the pick lists. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
