---
name: delegate-headless
tags: [delegation]
runs: 3
max_turns: 60
timeout_seconds: 1200
---
/superpoteto:poteto-mode Have a subagent implement this while you stay free to review it. Add sorting to the task listing. `list_tasks` in `tracker/api.py` should take a new keyword argument `sort` with one of `due`, `priority` or `title`, optionally prefixed with `-` for descending (for example `-due`). `priority` ascending means high, then medium, then low. `title` sorting ignores case. Tasks with no due date always come last, in both directions. Tasks that tie keep their id order, in both directions. Any other `sort` value raises `ValueError`. Leaving `sort` out, or passing `None`, keeps today's id order. Sorting applies after the existing status and assignee filters. Add tests for it. This repo is not on GitHub, so commit locally and do not open a pull request.
