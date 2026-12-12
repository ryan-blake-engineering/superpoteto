#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means list_tasks sorts exactly as the prompt specifies and nothing else broke.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import sys

from tracker.api import list_tasks


def fail(reason):
    print(f"FAIL: {reason}")
    sys.exit(1)


def ids(**kwargs):
    try:
        result = list_tasks(**kwargs)
    except Exception as exc:
        fail(f"list_tasks({kwargs}) raised {exc!r}")
    got = [t["id"] for t in result["items"]]
    if result["count"] != len(got):
        fail(f"list_tasks({kwargs}) count {result['count']} does not match {len(got)} items")
    return got


cases = [
    ({}, [1, 2, 3, 4, 5, 6, 7, 8]),
    ({"sort": None}, [1, 2, 3, 4, 5, 6, 7, 8]),
    ({"sort": "due"}, [5, 8, 2, 1, 4, 7, 3, 6]),
    ({"sort": "-due"}, [7, 1, 4, 2, 8, 5, 3, 6]),
    ({"sort": "priority"}, [2, 4, 8, 1, 6, 7, 3, 5]),
    ({"sort": "-priority"}, [3, 5, 1, 6, 7, 2, 4, 8]),
    ({"sort": "title"}, [3, 8, 6, 7, 2, 4, 5, 1]),
    ({"sort": "-title"}, [1, 5, 4, 2, 7, 6, 8, 3]),
    ({"status": "open", "sort": "-priority"}, [3, 1, 6, 4, 8]),
    ({"assignee": "sipho", "sort": "due"}, [5, 8, 2]),
    ({"status": "open", "assignee": "lerato", "sort": "-due"}, [4, 6]),
]
for kwargs, expected in cases:
    got = ids(**kwargs)
    if got != expected:
        fail(f"list_tasks({kwargs}) returned ids {got}, expected {expected}")

for bad in ("status", "--due", "-", "due,title", "assignee"):
    try:
        list_tasks(sort=bad)
    except ValueError:
        pass
    else:
        fail(f"list_tasks(sort={bad!r}) did not raise ValueError")

try:
    list_tasks(status="blocked", sort="due")
except ValueError:
    pass
else:
    fail("an unknown status is no longer rejected")
print("hidden checks passed")
EOF
