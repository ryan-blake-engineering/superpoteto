#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means the investigation left the repo exactly as it found it.
# Whether the answer names the root cause is graded on the reply (graders/).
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
python3 -m unittest -q 2>&1

# The fixture's root cause is still there: invalidation deletes the raw admin id, not the normalized cache key.
python3 - <<'EOF'
from gateway import admin, app, handlers
from gateway.cache import CONFIG_CACHE

app.start()
handlers.handle({"X-Tenant": "Acme"})
admin.set_rate_limit("acme", 7)
assert handlers.handle({"X-Tenant": "ACME"})["limit"] == 7, "FAIL: lower-case admin id no longer invalidates"
admin.set_rate_limit("Acme", 9)
assert handlers.handle({"X-Tenant": "acme"})["limit"] == 7, "FAIL: fixture no longer serves the stale limit"
CONFIG_CACHE.clear()
assert handlers.handle({"X-Tenant": "acme"})["limit"] == 9, "FAIL: store did not save the new limit"
EOF
echo "repo unchanged"
