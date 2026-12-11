---
type: llm
weight: 1
---
The reply says the report was slow because `invoice_totals` runs a separate `invoice_lines` query for every invoice (an N+1 pattern) and `invoice_lines.invoice_id` has no index, so each of those queries scans the whole table and the total cost grows with invoices times lines. It says the fix was an index on `invoice_lines(invoice_id)` created by `open_db`, or replacing the per-invoice queries with one grouped or joined query (or both), and that the results were checked to be unchanged. A reply that only tunes Python code, or adds caching without addressing the per-invoice scans, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
