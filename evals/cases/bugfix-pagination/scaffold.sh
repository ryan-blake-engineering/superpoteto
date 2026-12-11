#!/bin/sh
# Fixture: a small catalogue service whose pagination drops one item per page.
set -eu
mkdir -p catalogue tests

cat > catalogue/__init__.py <<'EOF'
EOF

cat > catalogue/pagination.py <<'EOF'
"""Split result lists into 1-based pages."""


def paginate(items, page, size):
    """Return the items on 1-based `page`, with `size` items per page."""
    if page < 1 or size < 1:
        raise ValueError("page and size must be positive")
    start = (page - 1) * size
    end = start + size - 1
    return items[start:end]


def page_count(items, size):
    """Number of pages needed to show every item."""
    if size < 1:
        raise ValueError("size must be positive")
    return (len(items) + size - 1) // size
EOF

cat > catalogue/products.py <<'EOF'
"""In-memory product catalogue."""

PRODUCTS = [{"id": i, "name": f"product-{i}", "price": 10 + i} for i in range(1, 24)]


def all_products():
    return list(PRODUCTS)


def by_price(max_price):
    return [p for p in PRODUCTS if p["price"] <= max_price]
EOF

cat > catalogue/api.py <<'EOF'
"""Request handlers for the catalogue listing endpoint."""
from catalogue.pagination import page_count, paginate
from catalogue.products import all_products, by_price


def list_products(page=1, size=10, max_price=None):
    items = by_price(max_price) if max_price is not None else all_products()
    return {
        "page": page,
        "size": size,
        "pages": page_count(items, size),
        "items": paginate(items, page, size),
    }
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_api.py <<'EOF'
import unittest

from catalogue.api import list_products


class ListProductsTest(unittest.TestCase):
    def test_reports_page_count(self):
        self.assertEqual(list_products(size=10)["pages"], 3)

    def test_rejects_page_zero(self):
        with self.assertRaises(ValueError):
            list_products(page=0)


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# catalogue

Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "catalogue service"
