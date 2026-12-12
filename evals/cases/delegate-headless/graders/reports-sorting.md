---
type: llm
weight: 1
---
The reply says `list_tasks` now accepts a `sort` argument for `due`, `priority` and `title`, with a `-` prefix for descending, that tasks without a due date stay last, that ties keep id order, and that unknown values raise `ValueError`. It says tests were added and the change was committed. A reply that says the feature is unfinished, or that leaves out one of the three fields, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
