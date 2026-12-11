---
type: llm
weight: 1
---
The reply says `python3 -m ledger export --format csv` now prints CSV with the header `date,category,description,amount`, amounts with two decimals (negative for refunds), and standard quoting for descriptions with commas or quotes. It says JSON is still the default, that tests were added, and that the change was committed. A reply that says the export is unfinished, or that JSON export was removed or changed, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
