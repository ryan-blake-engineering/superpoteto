#!/bin/sh
# Fixture: a user service whose lookup API is called from several modules.
set -eu
mkdir -p accounts tests

cat > accounts/__init__.py <<'EOF'
EOF

cat > accounts/store.py <<'EOF'
"""In-memory user store."""

_USERS = {
    1: {"id": 1, "name": "Ada", "active": True, "plan": "pro"},
    2: {"id": 2, "name": "Grace", "active": False, "plan": "free"},
    3: {"id": 3, "name": "Linus", "active": True, "plan": "free"},
}


def get_user_by_id(user_id):
    """Return the user with `user_id`, or None if there is none."""
    user = _USERS.get(user_id)
    return dict(user) if user else None


def all_user_ids():
    return sorted(_USERS)
EOF

cat > accounts/handlers.py <<'EOF'
"""HTTP-style handlers."""
from accounts.store import get_user_by_id


def show_user(user_id):
    user = get_user_by_id(user_id)
    if user is None:
        return {"status": 404}
    return {"status": 200, "user": user}
EOF

cat > accounts/billing.py <<'EOF'
"""Billing rules."""
from accounts import store

PRICES = {"free": 0, "pro": 12}


def monthly_charge(user_id):
    user = store.get_user_by_id(user_id)
    if user is None or not user["active"]:
        return 0
    return PRICES[user["plan"]]
EOF

cat > accounts/reports.py <<'EOF'
"""Reports over all users."""
from accounts.store import all_user_ids, get_user_by_id as lookup


def active_names():
    return [lookup(i)["name"] for i in all_user_ids() if lookup(i)["active"]]
EOF

cat > accounts/cli.py <<'EOF'
"""Command-line entry point: python3 -m accounts.cli <user id>."""
import sys

from accounts.store import get_user_by_id


def main(argv):
    user = get_user_by_id(int(argv[1]))
    print(user["name"] if user else "no such user")


if __name__ == "__main__":
    main(sys.argv)
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_accounts.py <<'EOF'
import unittest

from accounts.billing import monthly_charge
from accounts.handlers import show_user
from accounts.reports import active_names
from accounts.store import get_user_by_id


class AccountsTest(unittest.TestCase):
    def test_lookup(self):
        self.assertEqual(get_user_by_id(1)["name"], "Ada")
        self.assertIsNone(get_user_by_id(99))

    def test_handler(self):
        self.assertEqual(show_user(99), {"status": 404})

    def test_billing(self):
        self.assertEqual(monthly_charge(1), 12)
        self.assertEqual(monthly_charge(2), 0)

    def test_reports(self):
        self.assertEqual(active_names(), ["Ada", "Linus"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# accounts

Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "accounts service"
