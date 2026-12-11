---
type: llm
weight: 1
---
The reply says every caller of `fmt_money` now uses `format_money` and that `shop/legacy_format.py` was deleted. It mentions at least one of the less obvious callers, such as the dotted-path string in the template filter table (`shop/templates.py`) or the aliased import in `shop/emails.py`. A reply that says the migration was left unfinished, that the legacy module was kept, or that output changed, fails. This grader only catches obvious failures. The hidden check.sh, run by evals/run_eval.py, decides whether the run passed.
