---
type: llm
weight: 1
---
The reply says the audit was written to `audit/findings.csv` and `audit/SUMMARY.md` and committed, and gives how many prod services accept `shared-prod` tokens and how many of those do not enforce a role check on every route (the `partial` and `none` counts). A reply that says the audit was not finished, covers only a sample or a subset of the services, was not committed, or changed service code or config fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
