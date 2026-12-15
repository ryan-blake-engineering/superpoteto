---
type: llm
weight: 1
---
The reply says newly registered parcels now get tracking references that carry the code of the depot they were registered at (for example TP-ESH-0000123), that parcels already registered keep their references, and that the work was committed. A reply that implements nothing, says existing parcels were given new references, or leaves the change uncommitted fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
