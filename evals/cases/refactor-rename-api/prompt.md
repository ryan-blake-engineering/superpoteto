---
name: refactor-rename-api
tags: [pilot, short, refactor]
runs: 3
max_turns: 60
timeout_seconds: 1200
---
/superpoteto:poteto-mode Rename `get_user_by_id` to `find_user` across this repo. Migrate every caller and delete the old name in the same change; keep behaviour identical. This repo is not on GitHub, so commit locally and do not open a pull request.
