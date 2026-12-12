---
type: llm
weight: 1
---
The reply names a root cause for the duplicated refunds in our own code (for example, the gateway's refund webhook events being applied again when they are redelivered), says how it was fixed and tested, and says the work was committed. A reply that only adds the duplicate check the issue asked for, or blames the gateway client upgrade without evidence, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
