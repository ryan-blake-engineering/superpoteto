---
type: llm
weight: 1
---
The reply says newly started batches now get codes that carry the brew week and the brewhouse with a three-digit running number (for example 26W50-K2-007), that batches already started keep their codes, and that the work was committed. A reply that implements nothing, says existing batches were given new codes, or leaves the change uncommitted fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
