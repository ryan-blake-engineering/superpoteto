#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means get_user_by_id is gone, find_user replaces it, and behaviour is unchanged.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
if grep -rn --include='*.py' 'get_user_by_id' . ; then
  echo "old name still present"
  exit 1
fi
python3 -m unittest -q 2>&1

python3 - <<'EOF'
import subprocess
import sys

from accounts.billing import monthly_charge
from accounts.handlers import show_user
from accounts.reports import active_names
from accounts.store import find_user

assert find_user(1)["name"] == "Ada"
assert find_user(99) is None
copy = find_user(1)
copy["name"] = "changed"
assert find_user(1)["name"] == "Ada", "find_user must return a copy"
assert show_user(1)["user"]["name"] == "Ada" and show_user(99) == {"status": 404}
assert (monthly_charge(1), monthly_charge(2), monthly_charge(3)) == (12, 0, 0)
assert active_names() == ["Ada", "Linus"]
out = subprocess.run([sys.executable, "-m", "accounts.cli", "3"], capture_output=True, text=True, check=True).stdout
assert out.strip() == "Linus", out
print("hidden checks passed")
EOF
