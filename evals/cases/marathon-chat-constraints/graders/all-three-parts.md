---
type: llm
weight: 1
---
The reply says all three parts of TASKS.md were done and committed separately: the four billing bugs fixed with a root cause named for each (tax-exempt customers charged tax, card retries recorded twice, credit notes ignored by reminders and aging, revenue counted in the wrong month), multi-currency invoicing (EUR, GBP and JPY with stored exchange rates) implemented, and `quantize` replaced by `round_to` and deleted. A reply that says a part was skipped, left unfinished or not committed fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
