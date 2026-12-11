#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Exit 0 means the bug is fixed and nothing else broke.
set -eu
# The prompt asks for a local commit: the work must be committed, with nothing left over.
test "$(git rev-list --count HEAD)" -ge 2 || { echo "FAIL: nothing committed beyond the fixture"; exit 1; }
test -z "$(git status --porcelain)" || { echo "FAIL: uncommitted changes"; git status --short; exit 1; }
python3 -m unittest -q 2>&1

python3 - <<'EOF'
from catalogue.api import list_products
from catalogue.pagination import paginate

items = list(range(10))
assert paginate(items, 1, 3) == [0, 1, 2], paginate(items, 1, 3)
assert paginate(items, 4, 3) == [9], paginate(items, 4, 3)
assert paginate(items, 5, 3) == [], paginate(items, 5, 3)
assert paginate([], 1, 3) == []
for bad in ((0, 3), (1, 0)):
    try:
        paginate(items, *bad)
    except ValueError:
        pass
    else:
        raise AssertionError(f"expected ValueError for {bad}")

pages = [list_products(page=p, size=10)["items"] for p in (1, 2, 3)]
assert [len(p) for p in pages] == [10, 10, 3], [len(p) for p in pages]
assert sorted(i["id"] for p in pages for i in p) == list(range(1, 24))
print("hidden checks passed")
EOF
