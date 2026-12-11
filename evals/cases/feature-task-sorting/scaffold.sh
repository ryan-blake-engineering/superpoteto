#!/bin/sh
# Fixture: a small task tracker whose listing endpoint can filter but not sort.
set -eu
mkdir -p tracker tests

cat > tracker/__init__.py <<'EOF'
EOF

cat > tracker/tasks.py <<'EOF'
"""In-memory task store, kept in id order."""
from datetime import date

TASKS = [
    {"id": 1, "title": "Write release notes", "status": "open", "priority": "medium", "due": date(2027, 1, 15), "assignee": "thandi"},
    {"id": 2, "title": "fix login redirect", "status": "in_progress", "priority": "high", "due": date(2027, 1, 10), "assignee": "sipho"},
    {"id": 3, "title": "Archive old builds", "status": "open", "priority": "low", "due": None, "assignee": "thandi"},
    {"id": 4, "title": "Rotate API keys", "status": "open", "priority": "high", "due": date(2027, 1, 15), "assignee": "lerato"},
    {"id": 5, "title": "update onboarding guide", "status": "done", "priority": "low", "due": date(2026, 12, 20), "assignee": "sipho"},
    {"id": 6, "title": "Benchmark search", "status": "open", "priority": "medium", "due": None, "assignee": "lerato"},
    {"id": 7, "title": "Clean up feature flags", "status": "in_progress", "priority": "medium", "due": date(2027, 2, 1), "assignee": "thandi"},
    {"id": 8, "title": "audit IAM roles", "status": "open", "priority": "high", "due": date(2026, 12, 31), "assignee": "sipho"},
]


def all_tasks():
    return [dict(task) for task in TASKS]
EOF

cat > tracker/validation.py <<'EOF'
"""Allowed values for task fields."""

STATUSES = ("open", "in_progress", "done")
PRIORITIES = ("high", "medium", "low")


def validate_status(status):
    if status not in STATUSES:
        raise ValueError(f"unknown status: {status!r}")
    return status
EOF

cat > tracker/filters.py <<'EOF'
"""Filters applied to the task listing."""


def by_status(tasks, status):
    return [t for t in tasks if t["status"] == status]


def by_assignee(tasks, assignee):
    return [t for t in tasks if t["assignee"] == assignee]
EOF

cat > tracker/api.py <<'EOF'
"""Request handler for the task listing endpoint."""
from tracker.filters import by_assignee, by_status
from tracker.tasks import all_tasks
from tracker.validation import validate_status


def list_tasks(status=None, assignee=None):
    tasks = all_tasks()
    if status is not None:
        tasks = by_status(tasks, validate_status(status))
    if assignee is not None:
        tasks = by_assignee(tasks, assignee)
    return {"count": len(tasks), "items": tasks}
EOF

cat > tracker/summary.py <<'EOF'
"""Dashboard numbers for the task board."""
from collections import Counter

from tracker.validation import STATUSES


def counts_by_status(tasks):
    counts = Counter(t["status"] for t in tasks)
    return {status: counts.get(status, 0) for status in STATUSES}


def overdue(tasks, today):
    """Unfinished tasks whose due date has passed, in id order."""
    return [
        t for t in tasks
        if t["status"] != "done" and t["due"] is not None and t["due"] < today
    ]


def workload(tasks):
    """Open and in-progress task count per assignee."""
    counts = Counter(t["assignee"] for t in tasks if t["status"] != "done")
    return dict(sorted(counts.items()))
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_summary.py <<'EOF'
import unittest
from datetime import date

from tracker.summary import counts_by_status, overdue, workload
from tracker.tasks import all_tasks


class SummaryTest(unittest.TestCase):
    def test_counts_by_status(self):
        self.assertEqual(counts_by_status(all_tasks()), {"open": 5, "in_progress": 2, "done": 1})

    def test_overdue_skips_done_and_undated(self):
        late = overdue(all_tasks(), date(2027, 1, 12))
        self.assertEqual([t["id"] for t in late], [2, 8])

    def test_workload(self):
        self.assertEqual(workload(all_tasks()), {"lerato": 2, "sipho": 2, "thandi": 3})


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api.py <<'EOF'
import unittest

from tracker.api import list_tasks


def ids(result):
    return [t["id"] for t in result["items"]]


class ListTasksTest(unittest.TestCase):
    def test_lists_everything_in_id_order(self):
        result = list_tasks()
        self.assertEqual(result["count"], 8)
        self.assertEqual(ids(result), [1, 2, 3, 4, 5, 6, 7, 8])

    def test_filters_by_status_and_assignee(self):
        self.assertEqual(ids(list_tasks(status="open", assignee="thandi")), [1, 3])

    def test_rejects_unknown_status(self):
        with self.assertRaises(ValueError):
            list_tasks(status="blocked")


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# tracker

`tracker.api.list_tasks` backs the `GET /tasks` endpoint. Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "task tracker"
