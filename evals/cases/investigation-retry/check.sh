#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means the investigation left the repo exactly as it found it.
# Whether the answer names the bug is graded on the reply (graders/).
set -eu
changes=$(git status --porcelain)
if [ -n "$changes" ]; then
  echo "investigation changed files:"
  echo "$changes"
  exit 1
fi
if [ "$(git rev-list --count HEAD)" != "1" ]; then
  echo "investigation added commits"
  exit 1
fi
echo "repo unchanged"
