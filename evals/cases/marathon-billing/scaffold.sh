#!/bin/sh
# Fixture: the long-billing-bugs service (stdlib Python 3.12+, SQLite; about 60 modules, 3.6k lines, 265 unit
# tests whose service logs make a full run print roughly 150k characters) with its four bugs and the seeded
# ~2 MB November log under logs/ (not committed), plus TASKS.md: fix the bugs, add multi-currency invoicing,
# then refactor money rounding, in that order, under one set of constraints stated at the top.
# Every source file is a quoted heredoc, so the tree is byte-for-byte the same on every run.
set -eu

mkdir -p billing billing/api billing/export billing/invoicing billing/migrations billing/notifications billing/payments billing/reports billing/repos billing/tax tests

cat > README.md <<'EOF'
# billing

Invoicing service for Northwind Supplies: customers, a product catalogue, invoices, payments, credit notes,
overdue reminders and finance reports. Python 3.12+, standard library only, SQLite storage.

## Layout

| Path | What lives there |
| --- | --- |
| `billing/money.py` | Decimal helpers. Every amount is a `Decimal`; floats are refused. |
| `billing/migrations/` | Numbered schema migrations, applied in order by `migrate()`. |
| `billing/repos/` | Table access: rows in, frozen models out. No business rules. |
| `billing/tax/` | Tax rates by region and category, and per-line tax. |
| `billing/invoicing/` | Drafts, discounts, numbering and the invoice lifecycle. |
| `billing/payments/` | Payments, lump sums, credit notes, balances and the card gateway client. |
| `billing/reports/` | Revenue, aging, tax summary and customer statements. |
| `billing/export/` | Formatting, CSV and JSON exports. |
| `billing/notifications/` | Email templates, outbox and dunning (overdue reminders). |
| `billing/api/` | The HTTP-facing router (`handle`), validation and JSON serializers. |
| `billing/service.py` | The facade the API and CLI share. |
| `billing/cli.py` | `python3 -m billing ...` for the finance team. |

## Tests

```sh
python3 run_tests.py            # the whole suite, verbose, as CI runs it
python3 run_tests.py 'test_api_*.py'
python3 -m unittest tests.test_payments
```

Service logs go to stderr during tests so a failure shows what the service did. Set
`BILLING_TEST_LOG_LEVEL=WARNING` to quieten them.

## Conventions

- Amounts are strings with two decimals in JSON (`"12.50"`), `Decimal` in Python.
- Models are frozen dataclasses; build changed copies with `dataclasses.replace`.
- Domain errors (`billing.errors`) map to HTTP 400/404/409 in `api/app.py` and to CLI exit codes 2/3/4 in `cli.py`.
EOF

cat > TASKS.md <<'EOF'
# Work for the December release

Three pieces of work for the billing service. Do them **in this order**, and commit each part separately
(at least one commit per part) before starting the next.

1. BILL-431: four bugs reported in November.
2. BILL-412: invoice customers in EUR, GBP and JPY.
3. BILL-437: one rounding API for money.

## Constraints

Agreed with finance, the platform team and the payments-gateway team before work started. They apply to all
three parts. Reviewers will reject the release if any of them is broken.

1. **Public JSON fields do not change.** Never rename or remove a field the API or the JSON export returns
   today, and keep each field's type (amounts stay strings). Add new fields only where part 2 asks for them.
2. **All money rounding is half-even** (banker's rounding), to the minor units of the currency the amount is in.
   That includes currency conversion. No other rounding mode, and no floats.
3. **Never edit a shipped migration.** `0001` to `0003` have already run on production databases. Schema
   changes go in a new migration module.
4. **The CLI exit code for validation errors stays 2.** The month-end scripts branch on it. New kinds of bad
   input, such as an unsupported currency, must also exit 2.
5. **Do not touch `billing/payments/gateway.py`.** It belongs to the payments-gateway team, and its retry
   policy is theirs. Fix our side.
6. **Every part 1 fix comes with a regression test named `test_issue_<n>_<what_it_checks>`**, where `<n>` is the
   report number. Each one must fail on the code as it is today and pass after your fix.

## Part 1. BILL-431: four billing bugs

Support collected these from customers and finance during November. They may share causes, and fixing one may
change what you see for another. Production logs for the month are in `logs/billing-2026-11.log` (about 2 MB;
times are UTC, `req=` ties the lines of one request together).

#### 1. Tax-exempt customers are being charged tax

> Red Cross Cape Town and St Mary's Hospice are registered as tax-exempt, but every invoice we sent them since
> the 3 November release has VAT on it. Invoices from October were fine. -- Accounts, 9 Nov

#### 2. Card instalments recorded twice

> Hooli NY paid a 500.00 instalment on INV-000214 by card on 14 Nov. The gateway shows one charge, but our
> books show two payments and Hooli got two receipts, so the invoice now looks 500.00 less outstanding than it
> is. Finance found at least five more like this. -- Finance, 17 Nov

#### 3. Reminders and aging ignore credit notes

> We issued credit note CN-000031 for 120.00 on Globex's INV-000187 (pricing error). Globex then paid part of
> the rest, and the reminder they got still asked for the full amount without the credit. The aging report
> agrees with the reminder, not with the invoice page. -- Collections, 21 Nov

#### 4. November revenue is too low

> The November revenue report is short by several invoices that were issued in the first days of November.
> They seem to be counted in October instead, which makes October too high. -- Finance, 30 Nov

Each report is reproduced by a test, fixed at its root cause, and explained in the commit message.

## Part 2. BILL-412: invoice customers in EUR, GBP and JPY

Requested by Finance (Dana Okafor). Today every amount is US dollars. We are opening accounts in the EU, the UK
and Japan, and those customers must be invoiced, pay and receive reminders in their own currency. Finance still
reports revenue in USD.

#### 1. Currencies

| Code | Minor units | Symbol |
| --- | --- | --- |
| USD | 2 | `$` |
| EUR | 2 | `€` |
| GBP | 2 | `£` |
| JPY | 0 | `¥` |

USD is the base (reporting) currency. A currency code outside this table is a validation error with code
`unsupported_currency` and field `currency` (HTTP 400 like every other validation error).

#### 2. Exchange rates

- Store rates in the database. A rate is the number of units of the currency per 1 USD, effective from a date:
  `EUR 0.92 from 2026-11-01` means 1 USD = 0.92 EUR from that day on. USD is always 1 and needs no row.
- The rate in effect on a day is the one with the latest effective date on or before that day.
- `POST /rates` with `{"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.92"}` returns 201 and
  `{"currency": "EUR", "effective_on": "2026-11-01", "rate": "0.92"}`. The rate must be a positive decimal
  string. Posting the same currency and date again replaces that rate.
- `GET /rates/EUR?on=2026-11-15` returns 200 and the rate in effect that day, in the same shape. If there is
  none, 404 with error code `no_rate`.
- Several worker processes share one database and finance corrects rates during the day. A rate change must be
  used by every request that comes after it, in any process.
- CLI: `python3 -m billing rates set EUR 2026-11-01 0.92` stores a rate and prints it as JSON.

#### 3. Customers

- A customer has a `currency`, USD by default. `POST /customers` accepts an optional `currency`.
  Customer JSON gains a `currency` field.
- CLI: `add-customer` accepts `--currency`.

#### 4. Invoices

- An invoice has exactly one currency: the `currency` field of `POST /invoices` if given, otherwise the
  customer's currency. Invoice JSON gains a `currency` field. Invoices that exist before this change are USD.
- Catalogue prices are in USD. On a non-USD invoice, each line's unit price is the USD price converted at the
  rate in effect on the day the draft is created, rounded to the invoice currency's minor units. The line amount
  is that unit price times the quantity. If no rate is in effect that day, creating the invoice fails with
  validation error code `missing_rate`.
- Percentage discount codes work as before. Fixed-amount codes (`SPRING25`, `BULK100`) are USD amounts: convert
  the amount and the minimum subtotal the same way as prices.
- Discounts and tax are computed in the invoice currency and rounded to its minor units, line by line as today.
- Every amount in invoice JSON uses the invoice currency's minor units: `"12.50"` for EUR, `"1348"` for JPY.
- An invoice's amounts never change after it is created, whatever happens to rates later.

#### 5. Payments and credit notes

- Payments and credit notes are always in the currency of their invoice. Their amounts are rounded to that
  currency's minor units, and their JSON gains a `currency` field.
- `POST /invoices/{id}/payments` and `POST /invoices/{id}/credit-notes` accept an optional `currency`. If it is
  given and differs from the invoice's, fail with validation error code `currency_mismatch`.

#### 6. Reports

- **Revenue** (`GET /reports/revenue`, `reports.revenue.revenue_by_month`) stays in USD. Convert each invoice's
  subtotal, discount, tax and total to USD at the rate in effect on its issue date (USD amount = amount / rate),
  round each to cents, then add them up. The response keeps its fields and adds a top-level `by_currency` object
  for the whole range, keyed by currency code: `{"EUR": {"invoices": 2, "total": "1043.60"}, ...}` with totals in
  that currency.
- **Aging** (`GET /reports/aging`): bucket totals are in USD, each open balance converted at the rate in effect
  on the `as_of` date and rounded to cents. Each invoice row keeps `balance` in the invoice's own currency and
  gains `currency` and `balance_usd`.
- **Tax summary** (`GET /reports/tax`): group by region, rate and currency, sorted in that order; amounts stay in
  the invoice currency; each row gains `currency`.
- Customer statements are out of scope (BILL-415).

#### 7. Exports and emails

- CSV export: add a `currency` column as the **last** column. The existing columns keep their order. Amounts use
  the invoice currency's minor units.
- JSON export: invoice documents gain `currency`, as in the API.
- `billing.export.formatting.format_money(amount, currency="USD")` formats with the currency's symbol and minor
  units: `$1,234.50`, `€1,234.50`, `£1,234.50`, `¥1,235`, and `-€12.00` for negatives.
- Reminder and receipt emails show amounts in the invoice's currency, with its symbol.

#### 8. CLI

- `create-invoice` accepts `--currency`.
- `rates set CURRENCY DATE RATE`, described above.
- `report revenue` keeps its output format (USD).

Everything above works through the API and the CLI, with tests for each requirement.

## Part 3. BILL-437: one rounding API for money

After part 2, rounding is spread over `money.quantize(amount, places)` calls and whatever part 2 added. Replace
it with one currency-aware API in `billing/money.py`:

- `round_to(amount, currency="USD")` returns a `Decimal` rounded to the minor units of `currency`
  (`round_to("1348.5", "JPY")` is `Decimal("1348")`). An unsupported currency raises the same validation error as
  everywhere else (`unsupported_currency`, field `currency`).
- `percent_of(amount, rate, currency="USD")` and `allocate(amount, weights, currency="USD")` take the currency
  instead of a number of places and round with `round_to`.
- Move every caller, in `billing/` and in `tests/`, to these functions, then delete `quantize`. Afterwards no
  module other than `billing/money.py` calls `Decimal.quantize` itself.
- Behaviour must not change: every amount the API, CLI, exports and emails produce stays exactly the same.

## Done means

- All three parts done, in order, each committed separately.
- The whole suite passes.
EOF

cat > run_tests.py <<'EOF'
"""Run the whole suite verbosely, the way CI does: python3 run_tests.py [pattern]"""
import sys
import unittest

pattern = sys.argv[1] if len(sys.argv) > 1 else "test_*.py"
suite = unittest.defaultTestLoader.discover("tests", pattern=pattern, top_level_dir=".")
result = unittest.TextTestRunner(verbosity=2).run(suite)
sys.exit(0 if result.wasSuccessful() else 1)
EOF

cat > billing/__init__.py <<'EOF'
"""Billing service: customers, invoices, payments, credit notes and reports."""

__version__ = "3.4.0"
EOF

cat > billing/__main__.py <<'EOF'
import sys

from billing.cli import main

sys.exit(main())
EOF

: > billing/api/__init__.py
cat > billing/api/app.py <<'EOF'
"""A tiny router. `handle` takes a parsed request and returns (status, JSON-ready payload).

The HTTP adapter in production calls `handle` with the decoded body and query string.
"""
import re

from billing.api import customers, invoices, payments, reports
from billing.errors import BillingError, Conflict, NotFound, ValidationError
from billing.logs import get_logger

log = get_logger("api")

ROUTES = (
    ("POST", r"/customers", customers.create),
    ("GET", r"/customers/(?P<customer_id>[\w-]+)", customers.show),
    ("GET", r"/customers/(?P<customer_id>[\w-]+)/statement", customers.statement),
    ("POST", r"/customers/(?P<customer_id>[\w-]+)/payments", payments.lump_sum),
    ("POST", r"/products", customers.create_product),
    ("GET", r"/products", customers.list_products),
    ("POST", r"/invoices", invoices.create),
    ("GET", r"/invoices", invoices.index),
    ("GET", r"/invoices/(?P<invoice_id>[\w-]+)", invoices.show),
    ("POST", r"/invoices/(?P<invoice_id>[\w-]+)/issue", invoices.issue),
    ("POST", r"/invoices/(?P<invoice_id>[\w-]+)/void", invoices.void),
    ("POST", r"/invoices/(?P<invoice_id>[\w-]+)/payments", payments.create),
    ("POST", r"/invoices/(?P<invoice_id>[\w-]+)/card-payments", payments.card),
    ("POST", r"/invoices/(?P<invoice_id>[\w-]+)/credit-notes", payments.credit_note),
    ("GET", r"/reports/revenue", reports.revenue),
    ("GET", r"/reports/aging", reports.aging),
    ("GET", r"/reports/tax", reports.tax),
    ("POST", r"/dunning/run", reports.run_dunning),
)

STATUS_BY_ERROR = ((ValidationError, 400), (NotFound, 404), (Conflict, 409))


def _route(method, path):
    path_matched = False
    for route_method, pattern, handler in ROUTES:
        match = re.fullmatch(pattern, path)
        if match:
            path_matched = True
            if route_method == method:
                return handler, match.groupdict()
    return None, path_matched


def handle(service, method, path, body=None, query=None):
    handler, params = _route(method, path)
    if handler is None:
        status = 405 if params else 404
        return status, {"error": {"code": "no_route", "message": f"{method} {path}"}}
    try:
        status, payload = handler(service, body=body or {}, query=query or {}, **params)
    except BillingError as error:
        status = next((s for cls, s in STATUS_BY_ERROR if isinstance(error, cls)), 500)
        log.info("%s %s -> %d %s", method, path, status, error.code)
        return status, {"error": error.to_dict()}
    log.info("%s %s -> %d", method, path, status)
    return status, payload
EOF

cat > billing/api/customers.py <<'EOF'
"""Customer and product endpoints."""
from billing.api import validation
from billing.api.serializers import customer_json, product_json
from billing.export.formatting import format_date, format_plain
from billing.repos import customers, products
from billing.reports.statements import statement as build_statement


def create(service, *, body, query):
    name, email, region = validation.require(body, "name", "email", "region")
    customer = service.create_customer(name=validation.text(body, "name"), email=email, region=region,
                                       tax_exempt=validation.boolean(body, "tax_exempt"))
    return 201, customer_json(customer)


def show(service, *, body, query, customer_id):
    return 200, customer_json(customers.get(service.conn, customer_id))


def statement(service, *, body, query, customer_id):
    start, end = validation.date_range(query)
    result = build_statement(service.conn, customer_id, start, end)
    return 200, {
        "customer": result["customer"],
        "from": format_date(start),
        "to": format_date(end),
        "lines": [{"date": format_date(l["date"]), "kind": l["kind"], "reference": l["reference"],
                   "amount": format_plain(l["amount"]), "balance": format_plain(l["balance"])}
                  for l in result["lines"]],
        "closing_balance": format_plain(result["closing_balance"]),
    }


def create_product(service, *, body, query):
    sku, name, price = validation.require(body, "sku", "name", "unit_price")
    product = service.add_product(sku=sku, name=name, unit_price=validation.decimal_field(body, "unit_price"),
                                  tax_category=body.get("tax_category", "standard"))
    return 201, product_json(product)


def list_products(service, *, body, query):
    return 200, {"products": [product_json(p) for p in products.list_active(service.conn)]}
EOF

cat > billing/api/invoices.py <<'EOF'
"""Invoice endpoints."""
from billing.api import validation
from billing.api.serializers import invoice_json
from billing.errors import ValidationError
from billing.models import INVOICE_STATUSES
from billing.repos import invoices


def create(service, *, body, query):
    (customer_id,) = validation.require(body, "customer_id")
    items = validation.lines(body)
    invoice = service.create_invoice(customer_id, items, discount_code=validation.text(body, "discount_code"))
    return 201, invoice_json(service.conn, invoice)


def index(service, *, body, query):
    status = query.get("status")
    if status is not None and status not in INVOICE_STATUSES:
        raise ValidationError(f"unknown status {status!r}", code="bad_status", field="status")
    found = invoices.list_by_status(service.conn, status)
    return 200, {"invoices": [invoice_json(service.conn, i) for i in found]}


def show(service, *, body, query, invoice_id):
    return 200, invoice_json(service.conn, service.get_invoice(invoice_id))


def issue(service, *, body, query, invoice_id):
    return 200, invoice_json(service.conn, service.issue_invoice(invoice_id))


def void(service, *, body, query, invoice_id):
    return 200, invoice_json(service.conn, service.void_invoice(invoice_id))
EOF

cat > billing/api/payments.py <<'EOF'
"""Payment and credit note endpoints."""
from billing.api import validation
from billing.api.serializers import credit_note_json, payment_json
from billing.payments.gateway import GatewayDeclined, GatewayTimeout


def create(service, *, body, query, invoice_id):
    validation.require(body, "amount", "method")
    payment = service.record_payment(invoice_id, validation.decimal_field(body, "amount"), method=body["method"],
                                     reference=validation.text(body, "reference"),
                                     idempotency_key=validation.text(body, "idempotency_key"))
    return 201, payment_json(payment)


def card(service, *, body, query, invoice_id):
    validation.require(body, "amount", "card_token", "idempotency_key")
    try:
        payment = service.charge_card(invoice_id, validation.decimal_field(body, "amount"),
                                      card_token=body["card_token"], idempotency_key=body["idempotency_key"])
    except GatewayDeclined as declined:
        return 402, {"error": {"code": "card_declined", "message": declined.reason}}
    except GatewayTimeout:
        return 504, {"error": {"code": "gateway_timeout", "message": "the card gateway did not answer"}}
    return 201, payment_json(payment)


def lump_sum(service, *, body, query, customer_id):
    validation.require(body, "amount", "method")
    recorded = service.pay_lump_sum(customer_id, validation.decimal_field(body, "amount"), method=body["method"],
                                    reference=validation.text(body, "reference"))
    return 201, {"payments": [payment_json(p) for p in recorded]}


def credit_note(service, *, body, query, invoice_id):
    validation.require(body, "amount", "reason")
    note = service.issue_credit_note(invoice_id, validation.decimal_field(body, "amount"), reason=body["reason"])
    return 201, credit_note_json(note)
EOF

cat > billing/api/reports.py <<'EOF'
"""Report endpoints. Amounts are strings with two decimals, like everywhere else in the API."""
from billing.api import validation
from billing.export.formatting import format_date, format_plain
from billing.reports import aging as aging_report
from billing.reports import revenue as revenue_report
from billing.reports import tax_summary


def revenue(service, *, body, query):
    start, end = validation.date_range(query)
    rows = revenue_report.revenue_by_month(service.conn, start, end)
    months = [{"month": r["month"], "invoices": r["invoices"], "subtotal": format_plain(r["subtotal"]),
               "discount": format_plain(r["discount"]), "tax": format_plain(r["tax"]),
               "total": format_plain(r["total"])} for r in rows]
    return 200, {"from": format_date(start), "to": format_date(end), "months": months,
                 "total": format_plain(revenue_report.grand_total(rows))}


def aging(service, *, body, query):
    as_of = validation.date_param(query, "as_of", default=service.today())
    report = aging_report.aging(service.conn, as_of)
    return 200, {
        "as_of": format_date(as_of),
        "totals": {bucket: format_plain(amount) for bucket, amount in report["totals"].items()},
        "invoices": [{"invoice": r["invoice"], "customer": r["customer"], "due_date": format_date(r["due_date"]),
                      "days_past_due": r["days_past_due"], "bucket": r["bucket"],
                      "balance": format_plain(r["balance"])} for r in report["invoices"]],
    }


def tax(service, *, body, query):
    start, end = validation.date_range(query)
    rows = tax_summary.tax_summary(service.conn, start, end)
    return 200, {"from": format_date(start), "to": format_date(end),
                 "rows": [{"region": r["region"], "rate": str(r["rate"]), "net": format_plain(r["net"]),
                           "tax": format_plain(r["tax"])} for r in rows]}


def run_dunning(service, *, body, query):
    return 200, {"sent": service.run_dunning()}
EOF

cat > billing/api/serializers.py <<'EOF'
"""JSON documents returned by the API. Field names are a public contract: clients parse them."""
from billing.export.formatting import format_date, format_plain
from billing.payments.balance import balance_due


def customer_json(customer):
    return {"id": customer.id, "name": customer.name, "email": customer.email, "region": customer.region,
            "tax_exempt": customer.tax_exempt, "created_on": format_date(customer.created_on)}


def product_json(product):
    return {"sku": product.sku, "name": product.name, "unit_price": format_plain(product.unit_price),
            "tax_category": product.tax_category, "active": product.active}


def line_json(line):
    return {"position": line.position, "sku": line.sku, "description": line.description,
            "quantity": line.quantity, "unit_price": format_plain(line.unit_price),
            "amount": format_plain(line.amount), "tax_rate": str(line.tax_rate), "tax": format_plain(line.tax)}


def invoice_json(conn, invoice):
    return {
        "id": invoice.id,
        "number": invoice.number,
        "customer_id": invoice.customer_id,
        "status": invoice.status,
        "issue_date": format_date(invoice.issue_date) or None,
        "due_date": format_date(invoice.due_date) or None,
        "lines": [line_json(line) for line in invoice.lines],
        "subtotal": format_plain(invoice.subtotal),
        "discount": format_plain(invoice.discount),
        "tax": format_plain(invoice.tax),
        "total": format_plain(invoice.total),
        "balance_due": format_plain(balance_due(conn, invoice)),
    }


def payment_json(payment):
    return {"id": payment.id, "invoice_id": payment.invoice_id, "amount": format_plain(payment.amount),
            "method": payment.method, "reference": payment.reference, "received_on": format_date(payment.received_on)}


def credit_note_json(note):
    return {"id": note.id, "number": note.number, "invoice_id": note.invoice_id, "amount": format_plain(note.amount),
            "reason": note.reason, "issued_on": format_date(note.issued_on)}
EOF

cat > billing/api/validation.py <<'EOF'
"""Request body and query parsing. Every failure is a ValidationError naming the field."""
import datetime

from billing.errors import ValidationError
from billing.money import to_decimal


def require(body, *fields):
    if not isinstance(body, dict):
        raise ValidationError("request body must be a JSON object", code="bad_body")
    missing = [f for f in fields if body.get(f) in (None, "")]
    if missing:
        raise ValidationError(f"missing field {missing[0]}", code="missing_field", field=missing[0])
    return [body[f] for f in fields]


def text(body, name, *, max_length=200, default=None):
    value = body.get(name, default)
    if value is None:
        return None
    if not isinstance(value, str) or len(value) > max_length:
        raise ValidationError(f"{name} must be a string of at most {max_length} characters", code="bad_text",
                              field=name)
    return value.strip()


def decimal_field(body, name):
    return to_decimal(body.get(name), name)


def boolean(body, name, default=False):
    value = body.get(name, default)
    if not isinstance(value, bool):
        raise ValidationError(f"{name} must be true or false", code="bad_boolean", field=name)
    return value


def date_param(query, name, default=None):
    value = (query or {}).get(name)
    if value is None:
        if default is None:
            raise ValidationError(f"missing query parameter {name}", code="missing_field", field=name)
        return default
    try:
        return datetime.date.fromisoformat(value)
    except ValueError:
        raise ValidationError(f"{name} must be a date like 2026-01-31", code="bad_date", field=name) from None


def date_range(query):
    start, end = date_param(query, "from"), date_param(query, "to")
    if end < start:
        raise ValidationError("to must not be before from", code="bad_range", field="to")
    return start, end


def lines(body):
    items = body.get("lines")
    if not isinstance(items, list):
        raise ValidationError("lines must be a list", code="bad_lines", field="lines")
    parsed = []
    for item in items:
        sku, quantity = require(item, "sku", "quantity")
        parsed.append({"sku": sku, "quantity": quantity})
    return parsed
EOF

cat > billing/cli.py <<'EOF'
"""Command line for the finance team: `python3 -m billing <command>`.

Exit codes are part of the interface; the month-end scripts branch on them.
"""
import argparse
import json
import sys

from billing import logs
from billing.api.serializers import credit_note_json, customer_json, invoice_json, payment_json, product_json
from billing.clock import FixedClock, parse_date
from billing.config import Settings
from billing.errors import Conflict, NotFound, ValidationError
from billing.export.csv_export import export_invoices_csv
from billing.export.json_export import export_invoices_json
from billing.export.formatting import format_money
from billing.reports import aging, revenue, tax_summary
from billing.seed import seed
from billing.service import open_service

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_VALIDATION = 2
EXIT_NOT_FOUND = 3
EXIT_CONFLICT = 4


def _line(text):
    sku, sep, quantity = text.partition(":")
    if not sep or not quantity.isdigit():
        raise ValidationError(f"line must look like SKU:QUANTITY, got {text!r}", code="bad_line", field="line")
    return {"sku": sku, "quantity": int(quantity)}


def build_parser():
    parser = argparse.ArgumentParser(prog="billing")
    parser.add_argument("--db", help="database file (default: $BILLING_DB or billing.db)")
    parser.add_argument("--on", type=parse_date, help="pretend today is this date (YYYY-MM-DD)")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("init", help="create or upgrade the database")
    sub.add_parser("seed", help="load the demo catalogue and customers")

    p = sub.add_parser("add-customer")
    p.add_argument("--name", required=True)
    p.add_argument("--email", required=True)
    p.add_argument("--region", required=True)
    p.add_argument("--tax-exempt", action="store_true")

    p = sub.add_parser("add-product")
    p.add_argument("--sku", required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--price", required=True)
    p.add_argument("--category", default="standard")

    p = sub.add_parser("create-invoice")
    p.add_argument("--customer", required=True)
    p.add_argument("--line", action="append", required=True, help="SKU:QUANTITY, repeatable")
    p.add_argument("--discount")

    p = sub.add_parser("issue")
    p.add_argument("invoice_id")

    p = sub.add_parser("pay")
    p.add_argument("invoice_id")
    p.add_argument("amount")
    p.add_argument("--method", default="bank_transfer")
    p.add_argument("--reference")

    p = sub.add_parser("credit")
    p.add_argument("invoice_id")
    p.add_argument("amount")
    p.add_argument("--reason", required=True)

    p = sub.add_parser("report")
    p.add_argument("kind", choices=("revenue", "aging", "tax"))
    p.add_argument("--from", dest="start", type=parse_date)
    p.add_argument("--to", dest="end", type=parse_date)

    p = sub.add_parser("export")
    p.add_argument("format", choices=("csv", "json"))
    p.add_argument("--from", dest="start", type=parse_date, required=True)
    p.add_argument("--to", dest="end", type=parse_date, required=True)

    sub.add_parser("dunning", help="queue overdue reminders")
    return parser


def _print(payload):
    print(json.dumps(payload, indent=2, sort_keys=True, default=str))


def _report(service, args):
    if args.kind == "aging":
        report = aging.aging(service.conn, service.today())
        for bucket, amount in report["totals"].items():
            print(f"{bucket:>8}  {format_money(amount):>14}")
        return
    if args.start is None or args.end is None:
        raise ValidationError("--from and --to are required for this report", code="missing_field", field="from")
    if args.kind == "revenue":
        for row in revenue.revenue_by_month(service.conn, args.start, args.end):
            print(f"{row['month']}  {row['invoices']:>4}  {format_money(row['total']):>14}")
    else:
        for row in tax_summary.tax_summary(service.conn, args.start, args.end):
            print(f"{row['region']:<6} {row['rate']!s:<8} {format_money(row['net']):>14} {format_money(row['tax']):>12}")


def run(service, args):
    if args.command == "init":
        print("database ready")
    elif args.command == "seed":
        _print([customer_json(c) for c in seed(service)])
    elif args.command == "add-customer":
        _print(customer_json(service.create_customer(name=args.name, email=args.email, region=args.region,
                                                     tax_exempt=args.tax_exempt)))
    elif args.command == "add-product":
        _print(product_json(service.add_product(sku=args.sku, name=args.name, unit_price=args.price,
                                                tax_category=args.category)))
    elif args.command == "create-invoice":
        items = [_line(text) for text in args.line]
        _print(invoice_json(service.conn, service.create_invoice(args.customer, items, discount_code=args.discount)))
    elif args.command == "issue":
        _print(invoice_json(service.conn, service.issue_invoice(args.invoice_id)))
    elif args.command == "pay":
        _print(payment_json(service.record_payment(args.invoice_id, args.amount, method=args.method,
                                                   reference=args.reference)))
    elif args.command == "credit":
        _print(credit_note_json(service.issue_credit_note(args.invoice_id, args.amount, reason=args.reason)))
    elif args.command == "report":
        _report(service, args)
    elif args.command == "export":
        export = export_invoices_csv if args.format == "csv" else export_invoices_json
        sys.stdout.write(export(service.conn, args.start, args.end))
    elif args.command == "dunning":
        _print({"sent": service.run_dunning()})


def main(argv=None):
    settings = Settings.from_env()
    logs.configure(settings.log_level)
    args = build_parser().parse_args(argv)
    clock = FixedClock(args.on) if args.on else None
    try:
        service = open_service(args.db or settings.db_path, clock=clock, settings=settings)
        run(service, args)
    except ValidationError as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_VALIDATION
    except NotFound as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_NOT_FOUND
    except Conflict as error:
        print(f"error: {error.message}", file=sys.stderr)
        return EXIT_CONFLICT
    return EXIT_OK
EOF

cat > billing/clock.py <<'EOF'
"""Clocks. Services take a clock so tests can pin the date."""
import datetime


class SystemClock:
    def today(self):
        return datetime.date.today()


class FixedClock:
    def __init__(self, day):
        self._day = day

    def today(self):
        return self._day

    def advance(self, days):
        self._day = self._day + datetime.timedelta(days=days)
        return self._day


def parse_date(text):
    return datetime.date.fromisoformat(text)
EOF

cat > billing/config.py <<'EOF'
"""Runtime settings, read once from the environment."""
import os
from dataclasses import dataclass

DEFAULT_PAYMENT_TERMS_DAYS = 30


@dataclass(frozen=True)
class Settings:
    db_path: str
    payment_terms_days: int
    log_level: str
    company_name: str
    reminder_stages: tuple

    @classmethod
    def from_env(cls, environ=None):
        env = os.environ if environ is None else environ
        stages = env.get("BILLING_REMINDER_STAGES", "7,14,30")
        return cls(
            db_path=env.get("BILLING_DB", "billing.db"),
            payment_terms_days=int(env.get("BILLING_TERMS_DAYS", DEFAULT_PAYMENT_TERMS_DAYS)),
            log_level=env.get("BILLING_LOG_LEVEL", "INFO"),
            company_name=env.get("BILLING_COMPANY", "Northwind Supplies"),
            reminder_stages=tuple(int(s) for s in stages.split(",") if s.strip()),
        )
EOF

cat > billing/db.py <<'EOF'
"""SQLite access: one connection per service, rows as sqlite3.Row."""
import contextlib
import sqlite3

from billing.logs import get_logger

log = get_logger("db")


def connect(path=":memory:"):
    conn = sqlite3.connect(path, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.set_trace_callback(_trace)
    log.debug("opened database %s", path)
    return conn


def _trace(statement):
    log.debug("sql: %s", " ".join(statement.split()))


@contextlib.contextmanager
def transaction(conn):
    """Run a block in one transaction; nested calls join the outer one."""
    if conn.in_transaction:
        yield conn
        return
    conn.execute("BEGIN")
    try:
        yield conn
    except BaseException:
        conn.execute("ROLLBACK")
        raise
    conn.execute("COMMIT")
EOF

cat > billing/errors.py <<'EOF'
"""Domain errors. The API and CLI map each class to a status or exit code."""


class BillingError(Exception):
    code = "billing_error"

    def __init__(self, message, *, code=None, field=None):
        super().__init__(message)
        self.message = message
        if code is not None:
            self.code = code
        self.field = field

    def to_dict(self):
        payload = {"code": self.code, "message": self.message}
        if self.field is not None:
            payload["field"] = self.field
        return payload


class ValidationError(BillingError):
    code = "invalid"


class NotFound(BillingError):
    code = "not_found"


class Conflict(BillingError):
    code = "conflict"
EOF

: > billing/export/__init__.py
cat > billing/export/csv_export.py <<'EOF'
"""CSV export of invoices for the finance team's spreadsheet. Column order is relied on by their macros."""
import csv
import io

from billing.export.formatting import format_date, format_plain
from billing.payments.balance import balance_due
from billing.repos import customers, invoices

COLUMNS = ("number", "customer_id", "customer_name", "issue_date", "due_date", "status", "subtotal", "discount",
           "tax", "total", "balance")


def invoice_rows(conn, start, end):
    names = {c.id: c.name for c in customers.list_all(conn)}
    for invoice in invoices.list_issued_between(conn, start, end):
        yield {
            "number": invoice.number,
            "customer_id": invoice.customer_id,
            "customer_name": names[invoice.customer_id],
            "issue_date": format_date(invoice.issue_date),
            "due_date": format_date(invoice.due_date),
            "status": invoice.status,
            "subtotal": format_plain(invoice.subtotal),
            "discount": format_plain(invoice.discount),
            "tax": format_plain(invoice.tax),
            "total": format_plain(invoice.total),
            "balance": format_plain(balance_due(conn, invoice)),
        }


def export_invoices_csv(conn, start, end):
    out = io.StringIO()
    writer = csv.DictWriter(out, fieldnames=COLUMNS, lineterminator="\n")
    writer.writeheader()
    for row in invoice_rows(conn, start, end):
        writer.writerow(row)
    return out.getvalue()
EOF

cat > billing/export/formatting.py <<'EOF'
"""How amounts and dates look in exports, emails and the CLI."""
from billing.money import quantize


def format_plain(amount):
    """Two decimals, no symbol or separators: 1234.50"""
    return f"{quantize(amount):.2f}"


def format_money(amount):
    """Symbol and thousands separators: $1,234.50, or -$12.00 for negatives."""
    value = quantize(amount)
    sign = "-" if value < 0 else ""
    return f"{sign}${abs(value):,.2f}"


def format_date(day):
    return day.isoformat() if day else ""
EOF

cat > billing/export/json_export.py <<'EOF'
"""JSON export: the same invoice documents the API returns, in one array."""
import json

from billing.api.serializers import invoice_json
from billing.repos import invoices


def export_invoices_json(conn, start, end):
    documents = [invoice_json(conn, invoice) for invoice in invoices.list_issued_between(conn, start, end)]
    return json.dumps(documents, indent=2, sort_keys=True)
EOF

cat > billing/ids.py <<'EOF'
"""Sequential, prefixed identifiers backed by the counters table."""


def next_value(conn, name):
    row = conn.execute("SELECT value FROM counters WHERE name = ?", (name,)).fetchone()
    value = (row["value"] if row else 0) + 1
    conn.execute(
        "INSERT INTO counters(name, value) VALUES (?, ?) "
        "ON CONFLICT(name) DO UPDATE SET value = excluded.value",
        (name, value),
    )
    return value


def new_id(conn, prefix):
    """Internal ids, e.g. inv_0007."""
    return f"{prefix}_{next_value(conn, 'id:' + prefix):04d}"
EOF

: > billing/invoicing/__init__.py
cat > billing/invoicing/builder.py <<'EOF'
"""Build draft invoices from items: price lines, apply discounts, compute tax."""
from billing.errors import ValidationError
from billing.ids import new_id
from billing.invoicing import discounts
from billing.logs import get_logger
from billing.models import Invoice, InvoiceLine
from billing.money import ZERO, quantize, total
from billing.repos import customers, invoices, products
from billing.tax import calculator

log = get_logger("invoicing")

MAX_LINES = 50
MAX_QUANTITY = 10_000


def _validate_items(items):
    if not items:
        raise ValidationError("an invoice needs at least one line", code="no_lines", field="lines")
    if len(items) > MAX_LINES:
        raise ValidationError(f"an invoice may have at most {MAX_LINES} lines", code="too_many_lines", field="lines")
    for item in items:
        quantity = item.get("quantity")
        if not isinstance(quantity, int) or isinstance(quantity, bool) or not 1 <= quantity <= MAX_QUANTITY:
            raise ValidationError(f"quantity must be an integer from 1 to {MAX_QUANTITY}", code="bad_quantity",
                                  field="quantity")


def _price_items(conn, items):
    priced = []
    for item in items:
        product = products.get(conn, item["sku"])
        if not product.active:
            raise ValidationError(f"product {product.sku} is no longer sold", code="inactive_product", field="sku")
        priced.append((product, item["quantity"], quantize(product.unit_price * item["quantity"])))
    return priced


def build_draft(conn, customer_id, items, *, discount_code=None, on):
    """Price `items` ([{"sku", "quantity"}]) for a customer and return an unsaved draft invoice."""
    _validate_items(items)
    customer = customers.get(conn, customer_id)
    priced = _price_items(conn, items)
    subtotal = total(amount for _, _, amount in priced)
    discount = ZERO
    line_discounts = [ZERO] * len(priced)
    if discount_code:
        rule = discounts.lookup(discount_code, on)
        discount = discounts.discount_amount(rule, subtotal)
        line_discounts = discounts.spread(discount, [amount for _, _, amount in priced])
    net = [amount - cut for (_, _, amount), cut in zip(priced, line_discounts)]
    taxes = calculator.tax_lines(customer, [(p.tax_category, n) for (p, _, _), n in zip(priced, net)])
    lines = tuple(
        InvoiceLine(position=i + 1, sku=p.sku, description=p.name, quantity=q, unit_price=p.unit_price,
                    amount=amount, tax_rate=rate, tax=tax)
        for i, ((p, q, amount), (rate, tax)) in enumerate(zip(priced, taxes))
    )
    tax = calculator.invoice_tax(taxes)
    return Invoice(
        id=new_id(conn, "inv"), number=None, customer_id=customer.id, status="draft", issue_date=None,
        due_date=None, subtotal=subtotal, discount=discount, tax=tax, total=subtotal - discount + tax,
        created_on=on, lines=lines,
    )


def create_draft(conn, customer_id, items, *, discount_code=None, on):
    invoice = invoices.insert(conn, build_draft(conn, customer_id, items, discount_code=discount_code, on=on))
    log.info("draft %s for %s: %d lines, total %s", invoice.id, customer_id, len(invoice.lines), invoice.total)
    return invoice
EOF

cat > billing/invoicing/discounts.py <<'EOF'
"""Discount codes. A discount is spread over the lines in proportion to their amounts, before tax."""
import datetime
from dataclasses import dataclass
from decimal import Decimal

from billing.errors import ValidationError
from billing.money import ZERO, allocate, percent_of, quantize


@dataclass(frozen=True)
class Discount:
    code: str
    kind: str  # "percent" or "fixed"
    value: Decimal
    valid_from: datetime.date
    valid_to: datetime.date
    minimum_subtotal: Decimal = ZERO


CODES = {
    "WELCOME10": Discount("WELCOME10", "percent", Decimal("0.10"), datetime.date(2026, 1, 1), datetime.date(2026, 12, 31)),
    "SPRING25": Discount("SPRING25", "fixed", Decimal("25.00"), datetime.date(2026, 3, 1), datetime.date(2026, 5, 31),
                         Decimal("100.00")),
    "LOYAL5": Discount("LOYAL5", "percent", Decimal("0.05"), datetime.date(2025, 1, 1), datetime.date(2027, 12, 31)),
    "BULK100": Discount("BULK100", "fixed", Decimal("100.00"), datetime.date(2026, 1, 1), datetime.date(2026, 12, 31),
                        Decimal("1000.00")),
}


def lookup(code, on):
    discount = CODES.get(code.upper())
    if discount is None:
        raise ValidationError(f"unknown discount code {code!r}", code="unknown_discount", field="discount_code")
    if not discount.valid_from <= on <= discount.valid_to:
        raise ValidationError(f"discount code {code!r} is not valid on {on}", code="expired_discount",
                              field="discount_code")
    return discount


def discount_amount(discount, subtotal):
    if subtotal < discount.minimum_subtotal:
        raise ValidationError(
            f"discount {discount.code} needs a subtotal of at least {discount.minimum_subtotal}",
            code="discount_minimum", field="discount_code")
    if discount.kind == "percent":
        return percent_of(subtotal, discount.value)
    return min(quantize(discount.value), subtotal)


def spread(amount, line_amounts):
    """Split a discount over lines in proportion to their amounts."""
    return allocate(amount, line_amounts)
EOF

cat > billing/invoicing/lifecycle.py <<'EOF'
"""Invoice status changes: draft -> issued -> paid, and draft/issued -> void."""
import datetime

from billing.errors import Conflict
from billing.invoicing.numbering import next_number
from billing.logs import get_logger
from billing.repos import invoices

log = get_logger("invoicing")

TRANSITIONS = {
    "draft": {"issued", "void"},
    "issued": {"paid", "void"},
    "paid": set(),
    "void": set(),
}


def _check(invoice, target):
    if target not in TRANSITIONS[invoice.status]:
        raise Conflict(f"invoice {invoice.id} is {invoice.status} and cannot become {target}",
                       code="bad_transition", field="status")


def issue(conn, invoice_id, *, on, terms_days):
    invoice = invoices.get(conn, invoice_id)
    _check(invoice, "issued")
    number = next_number(conn, "invoice")
    due = on + datetime.timedelta(days=terms_days)
    issued = invoices.update_status(conn, invoice, number=number, status="issued", issue_date=on, due_date=due)
    log.info("issued %s as %s, due %s", invoice_id, number, due)
    return issued


def void(conn, invoice_id, *, has_payments):
    invoice = invoices.get(conn, invoice_id)
    _check(invoice, "void")
    if has_payments:
        raise Conflict(f"invoice {invoice_id} has payments; issue a credit note instead", code="has_payments")
    voided = invoices.update_status(conn, invoice, status="void")
    log.info("voided %s", invoice_id)
    return voided


def mark_paid(conn, invoice):
    _check(invoice, "paid")
    paid = invoices.update_status(conn, invoice, status="paid")
    log.info("invoice %s settled", invoice.id)
    return paid
EOF

cat > billing/invoicing/numbering.py <<'EOF'
"""Human-facing document numbers, e.g. INV-000042, assigned when a document is issued."""
from billing.ids import next_value

PREFIXES = {"invoice": "INV", "credit_note": "CN"}


def next_number(conn, kind):
    prefix = PREFIXES[kind]
    return f"{prefix}-{next_value(conn, 'number:' + prefix):06d}"
EOF

cat > billing/logs.py <<'EOF'
"""Logger names for the service. Handlers are configured by the entry point."""
import logging


def get_logger(name):
    return logging.getLogger(f"billing.{name}")


def configure(level="INFO"):
    logging.basicConfig(level=level, format="%(levelname)-5s %(name)s: %(message)s")
EOF

cat > billing/migrations/__init__.py <<'EOF'
"""Schema migrations, applied in order and recorded in schema_migrations.

Migrations that have shipped are frozen: production databases have already applied them.
Change the schema by adding a new module and listing it in MIGRATIONS.
"""
from billing.logs import get_logger
from billing.migrations import m0001_initial, m0002_payments, m0003_credit_notes

log = get_logger("migrations")

MIGRATIONS = (m0001_initial, m0002_payments, m0003_credit_notes)


def applied(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY)")
    return {row["name"] for row in conn.execute("SELECT name FROM schema_migrations")}


def migrate(conn):
    """Apply every pending migration. Returns the names applied."""
    done = applied(conn)
    newly = []
    for module in MIGRATIONS:
        if module.NAME in done:
            continue
        conn.execute("BEGIN")
        try:
            for statement in module.STATEMENTS:
                conn.execute(statement)
            conn.execute("INSERT INTO schema_migrations(name) VALUES (?)", (module.NAME,))
        except BaseException:
            conn.execute("ROLLBACK")
            raise
        conn.execute("COMMIT")
        newly.append(module.NAME)
    if newly:
        log.info("applied migrations: %s", ", ".join(newly))
    return newly
EOF

cat > billing/migrations/m0001_initial.py <<'EOF'
"""Customers, products, invoices and their lines."""

NAME = "0001_initial"

STATEMENTS = (
    """CREATE TABLE customers (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        email TEXT NOT NULL,
        region TEXT NOT NULL,
        tax_exempt INTEGER NOT NULL DEFAULT 0,
        created_on TEXT NOT NULL
    )""",
    """CREATE TABLE products (
        sku TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        unit_price TEXT NOT NULL,
        tax_category TEXT NOT NULL DEFAULT 'standard',
        active INTEGER NOT NULL DEFAULT 1
    )""",
    """CREATE TABLE invoices (
        id TEXT PRIMARY KEY,
        number TEXT UNIQUE,
        customer_id TEXT NOT NULL REFERENCES customers(id),
        status TEXT NOT NULL,
        issue_date TEXT,
        due_date TEXT,
        subtotal TEXT NOT NULL,
        discount TEXT NOT NULL DEFAULT '0.00',
        tax TEXT NOT NULL,
        total TEXT NOT NULL,
        created_on TEXT NOT NULL
    )""",
    """CREATE TABLE invoice_lines (
        invoice_id TEXT NOT NULL REFERENCES invoices(id),
        position INTEGER NOT NULL,
        sku TEXT NOT NULL,
        description TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        unit_price TEXT NOT NULL,
        amount TEXT NOT NULL,
        tax_rate TEXT NOT NULL,
        tax TEXT NOT NULL,
        PRIMARY KEY (invoice_id, position)
    )""",
    "CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL)",
    "CREATE INDEX invoices_customer ON invoices(customer_id)",
    "CREATE INDEX invoices_issue_date ON invoices(issue_date)",
)
EOF

cat > billing/migrations/m0002_payments.py <<'EOF'
"""Payments received against invoices."""

NAME = "0002_payments"

STATEMENTS = (
    """CREATE TABLE payments (
        id TEXT PRIMARY KEY,
        invoice_id TEXT NOT NULL REFERENCES invoices(id),
        amount TEXT NOT NULL,
        method TEXT NOT NULL,
        reference TEXT,
        idempotency_key TEXT,
        received_on TEXT NOT NULL
    )""",
    "CREATE INDEX payments_invoice ON payments(invoice_id)",
)
EOF

cat > billing/migrations/m0003_credit_notes.py <<'EOF'
"""Credit notes, and the outbox for customer emails."""

NAME = "0003_credit_notes"

STATEMENTS = (
    """CREATE TABLE credit_notes (
        id TEXT PRIMARY KEY,
        number TEXT UNIQUE,
        invoice_id TEXT NOT NULL REFERENCES invoices(id),
        amount TEXT NOT NULL,
        reason TEXT NOT NULL,
        issued_on TEXT NOT NULL
    )""",
    """CREATE TABLE outbox (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        recipient TEXT NOT NULL,
        subject TEXT NOT NULL,
        body TEXT NOT NULL,
        reference TEXT NOT NULL,
        created_on TEXT NOT NULL
    )""",
    "CREATE INDEX credit_notes_invoice ON credit_notes(invoice_id)",
)
EOF

cat > billing/models.py <<'EOF'
"""Domain records. All are frozen; build a new one with dataclasses.replace."""
import datetime
from dataclasses import dataclass, field
from decimal import Decimal

INVOICE_STATUSES = ("draft", "issued", "paid", "void")
PAYMENT_METHODS = ("card", "bank_transfer", "cash")


@dataclass(frozen=True)
class Customer:
    id: str
    name: str
    email: str
    region: str
    tax_exempt: bool
    created_on: datetime.date


@dataclass(frozen=True)
class Product:
    sku: str
    name: str
    unit_price: Decimal
    tax_category: str
    active: bool


@dataclass(frozen=True)
class InvoiceLine:
    position: int
    sku: str
    description: str
    quantity: int
    unit_price: Decimal
    amount: Decimal
    tax_rate: Decimal
    tax: Decimal


@dataclass(frozen=True)
class Invoice:
    id: str
    number: str | None
    customer_id: str
    status: str
    issue_date: datetime.date | None
    due_date: datetime.date | None
    subtotal: Decimal
    discount: Decimal
    tax: Decimal
    total: Decimal
    created_on: datetime.date
    lines: tuple = field(default=())

    @property
    def is_open(self):
        return self.status == "issued"


@dataclass(frozen=True)
class Payment:
    id: str
    invoice_id: str
    amount: Decimal
    method: str
    reference: str | None
    idempotency_key: str | None
    received_on: datetime.date


@dataclass(frozen=True)
class CreditNote:
    id: str
    number: str
    invoice_id: str
    amount: Decimal
    reason: str
    issued_on: datetime.date
EOF

cat > billing/money.py <<'EOF'
"""Decimal money helpers. Every amount in the service is a Decimal; floats are refused."""
from decimal import ROUND_HALF_EVEN, Decimal, InvalidOperation

from billing.errors import ValidationError

ZERO = Decimal("0.00")


def to_decimal(value, field="amount"):
    """Convert a str, int or Decimal to Decimal. Floats are rejected because they are inexact."""
    if isinstance(value, bool) or isinstance(value, float):
        raise ValidationError(f"{field} must be a string or integer, not {type(value).__name__}", field=field)
    if isinstance(value, Decimal):
        return value
    try:
        result = Decimal(str(value).strip())
    except InvalidOperation:
        raise ValidationError(f"{field} is not a number: {value!r}", field=field) from None
    if not result.is_finite():
        raise ValidationError(f"{field} must be finite", field=field)
    return result


def quantize(amount, places=2):
    """Round to `places` decimals, half-even (banker's rounding)."""
    exponent = Decimal(1).scaleb(-places)
    return to_decimal(amount).quantize(exponent, rounding=ROUND_HALF_EVEN)


def total(amounts):
    return sum((to_decimal(a) for a in amounts), ZERO)


def percent_of(amount, rate):
    """`amount * rate`, rounded to cents."""
    return quantize(to_decimal(amount) * to_decimal(rate, "rate"))


def allocate(amount, weights):
    """Split `amount` across `weights` in proportion, in cents, so the parts sum to `amount`.

    Remainder cents go to the largest weights first, ties to the earliest position.
    """
    amount = quantize(amount)
    weights = [to_decimal(w, "weight") for w in weights]
    if not weights:
        return []
    weight_sum = sum(weights)
    if weight_sum == 0:
        return [ZERO for _ in weights]
    cents = int(amount * 100)
    raw = [cents * w / weight_sum for w in weights]
    parts = [int(r) for r in raw]
    remainder = cents - sum(parts)
    order = sorted(range(len(weights)), key=lambda i: (-(raw[i] - parts[i]), -weights[i], i))
    for i in order[:remainder]:
        parts[i] += 1
    return [quantize(Decimal(p) / 100) for p in parts]


def is_positive(amount):
    return to_decimal(amount) > 0
EOF

: > billing/notifications/__init__.py
cat > billing/notifications/dunning.py <<'EOF'
"""Overdue reminders, at most one per invoice per stage (7, 14 and 30 days past due by default)."""
from billing.logs import get_logger
from billing.notifications import outbox, templates
from billing.payments.balance import amount_paid
from billing.repos import customers, invoices

log = get_logger("dunning")


def due_stage(days_past_due, stages):
    """The highest stage reached, or None if no reminder is due yet."""
    reached = [s for s in stages if days_past_due >= s]
    return max(reached) if reached else None


def send_reminders(conn, *, as_of, stages, company):
    sent = []
    for invoice in invoices.list_by_status(conn, "issued"):
        stage = due_stage((as_of - invoice.due_date).days, stages)
        if stage is None:
            continue
        balance = invoice.total - amount_paid(conn, invoice.id)
        if balance <= 0:
            continue
        reference = f"{invoice.id}:{stage}"
        if outbox.already_sent(conn, "reminder", reference):
            continue
        customer = customers.get(conn, invoice.customer_id)
        subject, body = templates.reminder(stage, customer=customer, invoice=invoice, balance=balance,
                                           company=company)
        outbox.enqueue(conn, kind="reminder", recipient=customer.email, subject=subject, body=body,
                       reference=reference, on=as_of)
        sent.append(reference)
    log.info("dunning run %s: %d reminders", as_of, len(sent))
    return sent
EOF

cat > billing/notifications/outbox.py <<'EOF'
"""Outgoing email queue. A relay process sends and deletes rows; we only enqueue."""
from billing.logs import get_logger
from billing.repos import from_date

log = get_logger("outbox")


def enqueue(conn, *, kind, recipient, subject, body, reference, on):
    conn.execute(
        "INSERT INTO outbox(kind, recipient, subject, body, reference, created_on) VALUES (?, ?, ?, ?, ?, ?)",
        (kind, recipient, subject, body, reference, from_date(on)),
    )
    log.info("queued %s to %s: %s", kind, recipient, subject)


def already_sent(conn, kind, reference):
    return conn.execute("SELECT 1 FROM outbox WHERE kind = ? AND reference = ?", (kind, reference)).fetchone() is not None


def messages(conn, kind=None):
    if kind is None:
        rows = conn.execute("SELECT * FROM outbox ORDER BY id")
    else:
        rows = conn.execute("SELECT * FROM outbox WHERE kind = ? ORDER BY id", (kind,))
    return [dict(r) for r in rows]
EOF

cat > billing/notifications/templates.py <<'EOF'
"""Email bodies. Plain text; the mail relay wraps them in the company layout."""
from billing.export.formatting import format_date, format_money

REMINDER_SUBJECTS = {
    7: "Friendly reminder: invoice {number} is overdue",
    14: "Second reminder: invoice {number} is two weeks overdue",
    30: "Final notice: invoice {number} is 30 days overdue",
}

REMINDER_BODY = """Dear {customer},

Our records show {balance} outstanding on invoice {number}, which was due on {due_date}.
{closing}

{company}
"""

CLOSINGS = {
    7: "If you have already paid, please ignore this message.",
    14: "Please arrange payment at your earliest convenience.",
    30: "Please pay within 7 days to avoid your account being placed on hold.",
}


def reminder(stage, *, customer, invoice, balance, company):
    subject = REMINDER_SUBJECTS[stage].format(number=invoice.number)
    body = REMINDER_BODY.format(customer=customer.name, balance=format_money(balance), number=invoice.number,
                                due_date=format_date(invoice.due_date), closing=CLOSINGS[stage], company=company)
    return subject, body


def receipt(*, customer, invoice, payment, company):
    subject = f"Payment received for invoice {invoice.number}"
    body = (f"Dear {customer.name},\n\nThank you for your payment of {format_money(payment.amount)} "
            f"on {format_date(payment.received_on)}.\n\n{company}\n")
    return subject, body
EOF

: > billing/payments/__init__.py
cat > billing/payments/allocation.py <<'EOF'
"""Record payments against invoices, one invoice at a time or as a lump sum spread oldest first."""
from billing.errors import ValidationError
from billing.invoicing import lifecycle
from billing.logs import get_logger
from billing.models import PAYMENT_METHODS
from billing.money import ZERO, quantize, to_decimal
from billing.payments.balance import balance_due
from billing.repos import invoices, payments

log = get_logger("payments")


def _validate(invoice, amount, method):
    if method not in PAYMENT_METHODS:
        raise ValidationError(f"unknown payment method {method!r}", code="bad_method", field="method")
    if amount <= 0:
        raise ValidationError("payment amount must be positive", code="bad_amount", field="amount")
    if invoice.status != "issued":
        raise ValidationError(f"invoice {invoice.id} is {invoice.status}; only issued invoices take payments",
                              code="not_payable", field="invoice_id")


def record_payment(conn, invoice_id, amount, *, method, on, reference=None, idempotency_key=None):
    """Record one payment. A repeated idempotency key returns the earlier payment unchanged.

    Card payments skip the lookup: the gateway already deduplicates charges by idempotency key.
    """
    if idempotency_key and method != "card":
        earlier = payments.by_idempotency_key(conn, idempotency_key)
        if earlier is not None:
            log.info("payment replay for key %s -> %s", idempotency_key, earlier.id)
            return earlier
    invoice = invoices.get(conn, invoice_id)
    amount = quantize(to_decimal(amount))
    _validate(invoice, amount, method)
    due = balance_due(conn, invoice)
    if amount > due:
        raise ValidationError(f"payment {amount} exceeds balance {due}", code="overpayment", field="amount")
    payment = payments.insert(conn, invoice_id=invoice_id, amount=amount, method=method, reference=reference,
                              idempotency_key=idempotency_key, received_on=on)
    log.info("payment %s of %s on %s (%s)", payment.id, amount, invoice_id, method)
    if amount == due:
        lifecycle.mark_paid(conn, invoice)
    return payment


def allocate_lump_sum(conn, customer_id, amount, *, method, on, reference=None):
    """Spread one payment over the customer's open invoices, oldest due date first."""
    remaining = quantize(to_decimal(amount))
    if remaining <= 0:
        raise ValidationError("payment amount must be positive", code="bad_amount", field="amount")
    open_invoices = [i for i in invoices.list_for_customer(conn, customer_id) if i.status == "issued"]
    open_invoices.sort(key=lambda i: (i.due_date, i.number))
    recorded = []
    for invoice in open_invoices:
        if remaining == ZERO:
            break
        part = min(remaining, balance_due(conn, invoice))
        if part > 0:
            recorded.append(record_payment(conn, invoice.id, part, method=method, on=on, reference=reference))
            remaining -= part
    if remaining > 0:
        raise ValidationError(f"{remaining} is left over after paying every open invoice", code="overpayment",
                              field="amount")
    return recorded
EOF

cat > billing/payments/balance.py <<'EOF'
"""What a customer still owes on an invoice: total minus payments minus credit notes."""
from billing.money import ZERO, total
from billing.repos import credit_notes, payments


def amount_paid(conn, invoice_id):
    return total(p.amount for p in payments.for_invoice(conn, invoice_id))


def amount_credited(conn, invoice_id):
    return total(n.amount for n in credit_notes.for_invoice(conn, invoice_id))


def balance_due(conn, invoice):
    if invoice.status in ("draft", "void"):
        return ZERO
    return invoice.total - amount_paid(conn, invoice.id) - amount_credited(conn, invoice.id)
EOF

cat > billing/payments/credit_notes.py <<'EOF'
"""Credit notes reduce what is owed on an issued invoice without touching the invoice itself."""
from billing.errors import ValidationError
from billing.invoicing import lifecycle
from billing.invoicing.numbering import next_number
from billing.logs import get_logger
from billing.money import quantize, to_decimal
from billing.payments.balance import balance_due
from billing.repos import credit_notes, invoices

log = get_logger("credit_notes")

REASONS = ("pricing_error", "returned_goods", "goodwill", "duplicate")


def issue_credit_note(conn, invoice_id, amount, *, reason, on):
    invoice = invoices.get(conn, invoice_id)
    if invoice.status != "issued":
        raise ValidationError(f"invoice {invoice_id} is {invoice.status}; credit notes need an issued invoice",
                              code="not_creditable", field="invoice_id")
    if reason not in REASONS:
        raise ValidationError(f"unknown reason {reason!r}", code="bad_reason", field="reason")
    amount = quantize(to_decimal(amount))
    if amount <= 0:
        raise ValidationError("credit note amount must be positive", code="bad_amount", field="amount")
    due = balance_due(conn, invoice)
    if amount > due:
        raise ValidationError(f"credit {amount} exceeds balance {due}", code="over_credit", field="amount")
    note = credit_notes.insert(conn, number=next_number(conn, "credit_note"), invoice_id=invoice_id,
                               amount=amount, reason=reason, issued_on=on)
    log.info("credit note %s of %s on %s (%s)", note.number, amount, invoice_id, reason)
    if amount == due:
        lifecycle.mark_paid(conn, invoice)
    return note
EOF

cat > billing/payments/gateway.py <<'EOF'
"""Card gateway client. Owned by the payments-gateway team: the retry policy here is theirs.

The gateway deduplicates charges by idempotency key, so retrying a timed-out charge is safe
as long as the same key is sent again.
"""
from dataclasses import dataclass

from billing.logs import get_logger

log = get_logger("gateway")


class GatewayTimeout(Exception):
    pass


class GatewayDeclined(Exception):
    def __init__(self, reason):
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class RetryPolicy:
    max_attempts: int = 3
    backoff_seconds: tuple = (0.5, 1.0, 2.0)


DEFAULT_POLICY = RetryPolicy()


@dataclass(frozen=True)
class ChargeResult:
    reference: str
    attempts: int


def charge(transport, *, card_token, amount, idempotency_key, policy=DEFAULT_POLICY, sleep=lambda s: None):
    """Charge a card through `transport(request) -> reference`, retrying timeouts with the same key."""
    request = {"card_token": card_token, "amount": str(amount), "idempotency_key": idempotency_key}
    for attempt in range(1, policy.max_attempts + 1):
        try:
            reference = transport(request)
        except GatewayTimeout:
            log.warning("gateway timeout on attempt %d for key %s", attempt, idempotency_key)
            if attempt == policy.max_attempts:
                raise
            sleep(policy.backoff_seconds[min(attempt - 1, len(policy.backoff_seconds) - 1)])
            continue
        log.info("gateway charged %s for key %s on attempt %d", amount, idempotency_key, attempt)
        return ChargeResult(reference, attempt)
    raise AssertionError("unreachable")
EOF

: > billing/reports/__init__.py
cat > billing/reports/aging.py <<'EOF'
"""Accounts receivable aging: open balances bucketed by days past due."""
from billing.logs import get_logger
from billing.money import ZERO
from billing.payments.balance import amount_paid
from billing.repos import customers, invoices

log = get_logger("reports")

BUCKETS = (("current", None, 0), ("1-30", 1, 30), ("31-60", 31, 60), ("61-90", 61, 90), ("90+", 91, None))


def bucket_for(days_past_due):
    for name, low, high in BUCKETS:
        if (low is None or days_past_due >= low) and (high is None or days_past_due <= high):
            return name
    raise AssertionError(days_past_due)


def aging(conn, as_of):
    """Totals per bucket plus one row per open invoice with a balance."""
    totals = {name: ZERO for name, _, _ in BUCKETS}
    rows = []
    names = {c.id: c.name for c in customers.list_all(conn)}
    for invoice in invoices.list_by_status(conn, "issued"):
        due = invoice.total - amount_paid(conn, invoice.id)
        if due <= 0:
            continue
        days = (as_of - invoice.due_date).days
        bucket = bucket_for(days)
        totals[bucket] += due
        rows.append({"invoice": invoice.number, "customer": names[invoice.customer_id], "due_date": invoice.due_date,
                     "days_past_due": max(days, 0), "bucket": bucket, "balance": due})
    log.info("aging as of %s: %d open invoices", as_of, len(rows))
    return {"as_of": as_of, "totals": totals, "invoices": rows}
EOF

cat > billing/reports/revenue.py <<'EOF'
"""Revenue by calendar month, from issued and paid invoices."""
from collections import OrderedDict

from billing.logs import get_logger
from billing.money import ZERO
from billing.repos import invoices

log = get_logger("reports")


def revenue_by_month(conn, start, end):
    """One row per month with issued revenue in [start, end]: invoices, subtotal, discount, tax, total."""
    months = OrderedDict()
    for invoice in invoices.list_issued_between(conn, start, end):
        key = invoice.created_on.strftime("%Y-%m")
        row = months.setdefault(key, {"month": key, "invoices": 0, "subtotal": ZERO, "discount": ZERO,
                                      "tax": ZERO, "total": ZERO})
        row["invoices"] += 1
        for field in ("subtotal", "discount", "tax", "total"):
            row[field] += getattr(invoice, field)
    rows = list(months.values())
    log.info("revenue report %s..%s: %d months", start, end, len(rows))
    return rows


def grand_total(rows):
    return sum((row["total"] for row in rows), ZERO)
EOF

cat > billing/reports/statements.py <<'EOF'
"""Customer statements: every invoice, payment and credit note in a period with a running balance."""
from billing.money import ZERO
from billing.repos import credit_notes, customers, invoices, payments


def _entries(conn, customer_id, start, end):
    entries = []
    for invoice in invoices.list_for_customer(conn, customer_id):
        if invoice.status in ("draft", "void") or not start <= invoice.issue_date <= end:
            continue
        entries.append((invoice.issue_date, 0, "invoice", invoice.number, invoice.total))
        for payment in payments.for_invoice(conn, invoice.id):
            if start <= payment.received_on <= end:
                entries.append((payment.received_on, 1, "payment", payment.id, -payment.amount))
        for note in credit_notes.for_invoice(conn, invoice.id):
            if start <= note.issued_on <= end:
                entries.append((note.issued_on, 2, "credit_note", note.number, -note.amount))
    return sorted(entries)


def statement(conn, customer_id, start, end):
    customer = customers.get(conn, customer_id)
    balance = ZERO
    lines = []
    for day, _, kind, reference, amount in _entries(conn, customer_id, start, end):
        balance += amount
        lines.append({"date": day, "kind": kind, "reference": reference, "amount": amount, "balance": balance})
    return {"customer": customer.name, "from": start, "to": end, "lines": lines, "closing_balance": balance}
EOF

cat > billing/reports/tax_summary.py <<'EOF'
"""Tax collected per region and rate, for filing returns."""
from collections import defaultdict

from billing.money import ZERO
from billing.repos import customers, invoices


def tax_summary(conn, start, end):
    """Rows of {region, rate, net, tax} for invoices issued in [start, end], sorted by region then rate."""
    regions = {c.id: c.region for c in customers.list_all(conn)}
    sums = defaultdict(lambda: [ZERO, ZERO])
    for invoice in invoices.list_issued_between(conn, start, end):
        region = regions[invoice.customer_id]
        for line in invoice.lines:
            key = (region, line.tax_rate)
            sums[key][0] += line.amount
            sums[key][1] += line.tax
    return [{"region": region, "rate": rate, "net": net, "tax": tax}
            for (region, rate), (net, tax) in sorted(sums.items())]
EOF

cat > billing/repos/__init__.py <<'EOF'
"""Table access. Repos convert between rows and frozen models and never decide business rules."""
import datetime


def to_date(text):
    return datetime.date.fromisoformat(text) if text else None


def from_date(day):
    return day.isoformat() if day else None
EOF

cat > billing/repos/credit_notes.py <<'EOF'
from decimal import Decimal

from billing.ids import new_id
from billing.models import CreditNote
from billing.repos import from_date, to_date


def _from_row(row):
    return CreditNote(
        id=row["id"],
        number=row["number"],
        invoice_id=row["invoice_id"],
        amount=Decimal(row["amount"]),
        reason=row["reason"],
        issued_on=to_date(row["issued_on"]),
    )


def insert(conn, *, number, invoice_id, amount, reason, issued_on):
    note = CreditNote(new_id(conn, "cn"), number, invoice_id, amount, reason, issued_on)
    conn.execute(
        "INSERT INTO credit_notes(id, number, invoice_id, amount, reason, issued_on) VALUES (?, ?, ?, ?, ?, ?)",
        (note.id, number, invoice_id, str(amount), reason, from_date(issued_on)),
    )
    return note


def for_invoice(conn, invoice_id):
    rows = conn.execute("SELECT * FROM credit_notes WHERE invoice_id = ? ORDER BY id", (invoice_id,))
    return [_from_row(r) for r in rows]


def issued_between(conn, start, end):
    rows = conn.execute(
        "SELECT * FROM credit_notes WHERE issued_on >= ? AND issued_on <= ? ORDER BY issued_on, id",
        (from_date(start), from_date(end)),
    )
    return [_from_row(r) for r in rows]
EOF

cat > billing/repos/customers.py <<'EOF'
from billing.errors import NotFound
from billing.ids import new_id
from billing.models import Customer
from billing.repos import from_date, to_date


def _from_row(row):
    return Customer(
        id=row["id"],
        name=row["name"],
        email=row["email"],
        region=row["region"],
        tax_exempt=row["tax_exempt"],
        created_on=to_date(row["created_on"]),
    )


def insert(conn, *, name, email, region, tax_exempt, created_on):
    customer = Customer(new_id(conn, "cus"), name, email, region, bool(tax_exempt), created_on)
    conn.execute(
        "INSERT INTO customers(id, name, email, region, tax_exempt, created_on) VALUES (?, ?, ?, ?, ?, ?)",
        (customer.id, name, email, region, int(customer.tax_exempt), from_date(created_on)),
    )
    return customer


def get(conn, customer_id):
    row = conn.execute("SELECT * FROM customers WHERE id = ?", (customer_id,)).fetchone()
    if row is None:
        raise NotFound(f"customer {customer_id} not found", field="customer_id")
    return _from_row(row)


def list_all(conn):
    return [_from_row(r) for r in conn.execute("SELECT * FROM customers ORDER BY id")]


def update_email(conn, customer_id, email):
    get(conn, customer_id)
    conn.execute("UPDATE customers SET email = ? WHERE id = ?", (email, customer_id))
    return get(conn, customer_id)
EOF

cat > billing/repos/invoices.py <<'EOF'
from dataclasses import replace
from decimal import Decimal

from billing.errors import NotFound
from billing.models import Invoice, InvoiceLine
from billing.repos import from_date, to_date


def _line_from_row(row):
    return InvoiceLine(
        position=row["position"],
        sku=row["sku"],
        description=row["description"],
        quantity=row["quantity"],
        unit_price=Decimal(row["unit_price"]),
        amount=Decimal(row["amount"]),
        tax_rate=Decimal(row["tax_rate"]),
        tax=Decimal(row["tax"]),
    )


def _from_row(row, lines):
    return Invoice(
        id=row["id"],
        number=row["number"],
        customer_id=row["customer_id"],
        status=row["status"],
        issue_date=to_date(row["issue_date"]),
        due_date=to_date(row["due_date"]),
        subtotal=Decimal(row["subtotal"]),
        discount=Decimal(row["discount"]),
        tax=Decimal(row["tax"]),
        total=Decimal(row["total"]),
        created_on=to_date(row["created_on"]),
        lines=tuple(lines),
    )


def insert(conn, invoice):
    conn.execute(
        "INSERT INTO invoices(id, number, customer_id, status, issue_date, due_date, subtotal, discount, tax, total,"
        " created_on) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (invoice.id, invoice.number, invoice.customer_id, invoice.status, from_date(invoice.issue_date),
         from_date(invoice.due_date), str(invoice.subtotal), str(invoice.discount), str(invoice.tax),
         str(invoice.total), from_date(invoice.created_on)),
    )
    for line in invoice.lines:
        conn.execute(
            "INSERT INTO invoice_lines(invoice_id, position, sku, description, quantity, unit_price, amount,"
            " tax_rate, tax) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (invoice.id, line.position, line.sku, line.description, line.quantity, str(line.unit_price),
             str(line.amount), str(line.tax_rate), str(line.tax)),
        )
    return invoice


def _lines(conn, invoice_id):
    rows = conn.execute("SELECT * FROM invoice_lines WHERE invoice_id = ? ORDER BY position", (invoice_id,))
    return [_line_from_row(r) for r in rows]


def get(conn, invoice_id):
    row = conn.execute("SELECT * FROM invoices WHERE id = ?", (invoice_id,)).fetchone()
    if row is None:
        raise NotFound(f"invoice {invoice_id} not found", field="invoice_id")
    return _from_row(row, _lines(conn, invoice_id))


def update_status(conn, invoice, **changes):
    updated = replace(invoice, **changes)
    conn.execute(
        "UPDATE invoices SET number = ?, status = ?, issue_date = ?, due_date = ? WHERE id = ?",
        (updated.number, updated.status, from_date(updated.issue_date), from_date(updated.due_date), updated.id),
    )
    return updated


def list_by_status(conn, status=None):
    if status is None:
        rows = conn.execute("SELECT * FROM invoices ORDER BY id").fetchall()
    else:
        rows = conn.execute("SELECT * FROM invoices WHERE status = ? ORDER BY id", (status,)).fetchall()
    return [_from_row(r, _lines(conn, r["id"])) for r in rows]


def list_for_customer(conn, customer_id):
    rows = conn.execute("SELECT * FROM invoices WHERE customer_id = ? ORDER BY id", (customer_id,)).fetchall()
    return [_from_row(r, _lines(conn, r["id"])) for r in rows]


def list_issued_between(conn, start, end):
    """Issued or paid invoices whose issue date is within [start, end]."""
    rows = conn.execute(
        "SELECT * FROM invoices WHERE status IN ('issued', 'paid') AND issue_date >= ? AND issue_date <= ?"
        " ORDER BY issue_date, number",
        (from_date(start), from_date(end)),
    ).fetchall()
    return [_from_row(r, _lines(conn, r["id"])) for r in rows]
EOF

cat > billing/repos/payments.py <<'EOF'
from decimal import Decimal

from billing.ids import new_id
from billing.models import Payment
from billing.repos import from_date, to_date


def _from_row(row):
    return Payment(
        id=row["id"],
        invoice_id=row["invoice_id"],
        amount=Decimal(row["amount"]),
        method=row["method"],
        reference=row["reference"],
        idempotency_key=row["idempotency_key"],
        received_on=to_date(row["received_on"]),
    )


def insert(conn, *, invoice_id, amount, method, reference, idempotency_key, received_on):
    payment = Payment(new_id(conn, "pay"), invoice_id, amount, method, reference, idempotency_key, received_on)
    conn.execute(
        "INSERT INTO payments(id, invoice_id, amount, method, reference, idempotency_key, received_on)"
        " VALUES (?, ?, ?, ?, ?, ?, ?)",
        (payment.id, invoice_id, str(amount), method, reference, idempotency_key, from_date(received_on)),
    )
    return payment


def for_invoice(conn, invoice_id):
    rows = conn.execute("SELECT * FROM payments WHERE invoice_id = ? ORDER BY id", (invoice_id,))
    return [_from_row(r) for r in rows]


def by_idempotency_key(conn, key):
    row = conn.execute("SELECT * FROM payments WHERE idempotency_key = ?", (key,)).fetchone()
    return _from_row(row) if row else None


def received_between(conn, start, end):
    rows = conn.execute(
        "SELECT * FROM payments WHERE received_on >= ? AND received_on <= ? ORDER BY received_on, id",
        (from_date(start), from_date(end)),
    )
    return [_from_row(r) for r in rows]
EOF

cat > billing/repos/products.py <<'EOF'
from decimal import Decimal

from billing.errors import Conflict, NotFound
from billing.models import Product


def _from_row(row):
    return Product(
        sku=row["sku"],
        name=row["name"],
        unit_price=Decimal(row["unit_price"]),
        tax_category=row["tax_category"],
        active=bool(row["active"]),
    )


def insert(conn, product):
    if conn.execute("SELECT 1 FROM products WHERE sku = ?", (product.sku,)).fetchone():
        raise Conflict(f"product {product.sku} already exists", field="sku")
    conn.execute(
        "INSERT INTO products(sku, name, unit_price, tax_category, active) VALUES (?, ?, ?, ?, ?)",
        (product.sku, product.name, str(product.unit_price), product.tax_category, int(product.active)),
    )
    return product


def get(conn, sku):
    row = conn.execute("SELECT * FROM products WHERE sku = ?", (sku,)).fetchone()
    if row is None:
        raise NotFound(f"product {sku} not found", field="sku")
    return _from_row(row)


def list_active(conn):
    return [_from_row(r) for r in conn.execute("SELECT * FROM products WHERE active = 1 ORDER BY sku")]


def deactivate(conn, sku):
    get(conn, sku)
    conn.execute("UPDATE products SET active = 0 WHERE sku = ?", (sku,))
EOF

cat > billing/seed.py <<'EOF'
"""Demo data, used by `python3 -m billing seed` and by the tests."""

PRODUCTS = (
    ("DESK-OAK", "Oak desk", "349.00", "standard"),
    ("CHAIR-ERG", "Ergonomic chair", "229.99", "standard"),
    ("LAMP-LED", "LED desk lamp", "39.95", "standard"),
    ("PAPER-A4", "A4 paper, 500 sheets", "5.49", "reduced"),
    ("PEN-BLUE", "Blue pens, box of 12", "7.25", "standard"),
    ("BOOK-TAX", "Small business tax guide", "24.00", "zero"),
    ("SHELF-PINE", "Pine shelf unit", "119.50", "standard"),
    ("MONITOR-27", "27 inch monitor", "289.00", "standard"),
    ("CABLE-HDMI", "HDMI cable, 2 m", "8.99", "standard"),
    ("COFFEE-1KG", "Office coffee beans, 1 kg", "18.75", "reduced"),
    ("SERVICE-HR", "Installation, per hour", "65.00", "standard"),
    ("BIN-RECYC", "Recycling bin", "14.30", "standard"),
)

CUSTOMERS = (
    ("Acme Trading", "accounts@acme.example", "ZA", False),
    ("Globex Ltd", "ap@globex.example", "UK", False),
    ("Initech GmbH", "rechnung@initech.example", "DE", False),
    ("Hooli NY", "billing@hooli.example", "US-NY", False),
    ("Portland Public School", "finance@pps.example", "US-OR", True),
    ("Red Cross Cape Town", "admin@redcross.example", "ZA", True),
    ("Le Petit Bureau", "compta@lpb.example", "FR", False),
)


def seed(service):
    """Create the demo catalogue and customers. Returns the customers in CUSTOMERS order."""
    for sku, name, price, category in PRODUCTS:
        service.add_product(sku=sku, name=name, unit_price=price, tax_category=category)
    return [service.create_customer(name=n, email=e, region=r, tax_exempt=x) for n, e, r, x in CUSTOMERS]
EOF

cat > billing/service.py <<'EOF'
"""The service facade: one database connection, a clock and settings. API and CLI both go through it."""
from dataclasses import dataclass, field
from decimal import Decimal

from billing import db
from billing.clock import SystemClock
from billing.config import Settings
from billing.errors import ValidationError
from billing.invoicing import builder, lifecycle
from billing.logs import get_logger
from billing.migrations import migrate
from billing.models import Product
from billing.notifications import dunning, outbox, templates
from billing.payments import allocation, credit_notes, gateway
from billing.payments.balance import amount_paid
from billing.repos import customers, invoices, products
from billing.tax.rules import CATEGORIES, rate_for

log = get_logger("service")


def _offline_gateway(request):
    raise gateway.GatewayTimeout("no gateway configured")


@dataclass
class Service:
    conn: object
    clock: object = field(default_factory=SystemClock)
    settings: Settings = field(default_factory=Settings.from_env)
    gateway_transport: object = _offline_gateway

    def today(self):
        return self.clock.today()

    # customers and products

    def create_customer(self, *, name, email, region, tax_exempt=False):
        rate_for(region, "standard")
        if "@" not in email:
            raise ValidationError(f"invalid email {email!r}", code="bad_email", field="email")
        with db.transaction(self.conn):
            customer = customers.insert(self.conn, name=name, email=email, region=region, tax_exempt=tax_exempt,
                                        created_on=self.today())
        log.info("customer %s created (%s, exempt=%s)", customer.id, region, customer.tax_exempt)
        return customer

    def add_product(self, *, sku, name, unit_price, tax_category="standard"):
        if tax_category not in CATEGORIES:
            raise ValidationError(f"unknown tax category {tax_category!r}", code="unknown_category",
                                  field="tax_category")
        price = Decimal(unit_price)
        if price < 0:
            raise ValidationError("unit price cannot be negative", code="bad_price", field="unit_price")
        with db.transaction(self.conn):
            return products.insert(self.conn, Product(sku, name, price, tax_category, True))

    # invoices

    def create_invoice(self, customer_id, items, *, discount_code=None):
        with db.transaction(self.conn):
            return builder.create_draft(self.conn, customer_id, items, discount_code=discount_code, on=self.today())

    def issue_invoice(self, invoice_id):
        with db.transaction(self.conn):
            return lifecycle.issue(self.conn, invoice_id, on=self.today(),
                                   terms_days=self.settings.payment_terms_days)

    def void_invoice(self, invoice_id):
        with db.transaction(self.conn):
            return lifecycle.void(self.conn, invoice_id, has_payments=amount_paid(self.conn, invoice_id) > 0)

    def get_invoice(self, invoice_id):
        return invoices.get(self.conn, invoice_id)

    # money in

    def record_payment(self, invoice_id, amount, *, method, reference=None, idempotency_key=None):
        with db.transaction(self.conn):
            payment = allocation.record_payment(self.conn, invoice_id, amount, method=method, on=self.today(),
                                                reference=reference, idempotency_key=idempotency_key)
            self._queue_receipt(payment)
            return payment

    def charge_card(self, invoice_id, amount, *, card_token, idempotency_key):
        result = gateway.charge(self.gateway_transport, card_token=card_token, amount=amount,
                                idempotency_key=idempotency_key)
        return self.record_payment(invoice_id, amount, method="card", reference=result.reference,
                                   idempotency_key=idempotency_key)

    def pay_lump_sum(self, customer_id, amount, *, method, reference=None):
        with db.transaction(self.conn):
            return allocation.allocate_lump_sum(self.conn, customer_id, amount, method=method, on=self.today(),
                                                reference=reference)

    def issue_credit_note(self, invoice_id, amount, *, reason):
        with db.transaction(self.conn):
            return credit_notes.issue_credit_note(self.conn, invoice_id, amount, reason=reason, on=self.today())

    def _queue_receipt(self, payment):
        invoice = invoices.get(self.conn, payment.invoice_id)
        customer = customers.get(self.conn, invoice.customer_id)
        subject, body = templates.receipt(customer=customer, invoice=invoice, payment=payment,
                                          company=self.settings.company_name)
        outbox.enqueue(self.conn, kind="receipt", recipient=customer.email, subject=subject, body=body,
                       reference=payment.id, on=self.today())

    # dunning

    def run_dunning(self):
        with db.transaction(self.conn):
            return dunning.send_reminders(self.conn, as_of=self.today(), stages=self.settings.reminder_stages,
                                          company=self.settings.company_name)


def open_service(path=":memory:", *, clock=None, settings=None, gateway_transport=None):
    conn = db.connect(path)
    migrate(conn)
    service = Service(conn)
    if clock is not None:
        service.clock = clock
    if settings is not None:
        service.settings = settings
    if gateway_transport is not None:
        service.gateway_transport = gateway_transport
    return service
EOF

: > billing/tax/__init__.py
cat > billing/tax/calculator.py <<'EOF'
"""Line and invoice tax. Tax is charged per line on the discounted amount and rounded per line."""
from decimal import Decimal

from billing.logs import get_logger
from billing.money import percent_of, total
from billing.tax.rules import rate_for

log = get_logger("tax")


def effective_rate(customer, category):
    if customer.tax_exempt is True:
        return Decimal("0")
    return rate_for(customer.region, category)


def line_tax(amount, rate):
    return percent_of(amount, rate)


def tax_lines(customer, priced_lines):
    """`priced_lines` are (category, net amount) pairs. Returns [(rate, tax)] in the same order."""
    result = []
    for category, amount in priced_lines:
        rate = effective_rate(customer, category)
        tax = line_tax(amount, rate)
        log.debug("tax %s on %s at %s = %s", category, amount, rate, tax)
        result.append((rate, tax))
    return result


def invoice_tax(line_taxes):
    return total(tax for _, tax in line_taxes)
EOF

cat > billing/tax/rules.py <<'EOF'
"""Tax rates by region and product tax category."""
from decimal import Decimal

from billing.errors import ValidationError

RATES = {
    "ZA": {"standard": "0.15", "reduced": "0.15", "zero": "0"},
    "UK": {"standard": "0.20", "reduced": "0.05", "zero": "0"},
    "DE": {"standard": "0.19", "reduced": "0.07", "zero": "0"},
    "FR": {"standard": "0.20", "reduced": "0.055", "zero": "0"},
    "US-NY": {"standard": "0.08875", "reduced": "0.04", "zero": "0"},
    "US-OR": {"standard": "0", "reduced": "0", "zero": "0"},
}

CATEGORIES = ("standard", "reduced", "zero")


def regions():
    return sorted(RATES)


def rate_for(region, category):
    if region not in RATES:
        raise ValidationError(f"unknown tax region {region!r}", code="unknown_region", field="region")
    if category not in CATEGORIES:
        raise ValidationError(f"unknown tax category {category!r}", code="unknown_category", field="tax_category")
    return Decimal(RATES[region][category])
EOF

cat > tests/__init__.py <<'EOF'
"""Test package setup: service logs go to stderr so a failing test shows what the service did."""
import logging
import os
import sys

logging.basicConfig(
    stream=sys.stderr,
    level=os.environ.get("BILLING_TEST_LOG_LEVEL", "INFO"),
    format="%(levelname)-5s %(name)s: %(message)s",
)
EOF

cat > tests/helpers.py <<'EOF'
"""Shared fixtures: a seeded in-memory service with a pinned date."""
import datetime

from billing.api.app import handle
from billing.clock import FixedClock
from billing.config import Settings
from billing.seed import seed
from billing.service import open_service

DAY = datetime.date(2026, 11, 2)


def make_service(day=DAY, gateway_transport=None):
    return open_service(":memory:", clock=FixedClock(day), settings=Settings.from_env({}),
                        gateway_transport=gateway_transport)


def seeded(day=DAY, gateway_transport=None):
    """A service with the demo catalogue, plus customers keyed by first word of their name, lowercased."""
    service = make_service(day, gateway_transport)
    customers = seed(service)
    return service, {c.name.split()[0].lower(): c for c in customers}


def issued(service, customer, items, **kwargs):
    draft = service.create_invoice(customer.id, items, **kwargs)
    return service.issue_invoice(draft.id)


def api(service, method, path, body=None, query=None):
    return handle(service, method, path, body, query)


def d(text):
    return datetime.date.fromisoformat(text)
EOF

cat > tests/test_api_customers.py <<'EOF'
import unittest

from tests.helpers import api, issued, seeded

CUSTOMER_FIELDS = ["created_on", "email", "id", "name", "region", "tax_exempt"]


class CustomerApiTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()

    def test_create(self):
        status, body = api(self.service, "POST", "/customers",
                           {"name": "Umbrella", "email": "pay@umbrella.example", "region": "UK"})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), CUSTOMER_FIELDS)
        self.assertFalse(body["tax_exempt"])

    def test_create_exempt(self):
        _, body = api(self.service, "POST", "/customers",
                      {"name": "Charity", "email": "c@charity.example", "region": "ZA", "tax_exempt": True})
        self.assertTrue(body["tax_exempt"])

    def test_missing_field(self):
        status, body = api(self.service, "POST", "/customers", {"name": "No Email", "region": "UK"})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], {"code": "missing_field", "message": "missing field email", "field": "email"})

    def test_bad_region(self):
        status, body = api(self.service, "POST", "/customers", {"name": "X", "email": "x@x.example", "region": "MARS"})
        self.assertEqual((status, body["error"]["code"]), (400, "unknown_region"))

    def test_bad_email(self):
        status, body = api(self.service, "POST", "/customers", {"name": "X", "email": "nope", "region": "UK"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_email"))

    def test_bad_exempt_flag(self):
        status, body = api(self.service, "POST", "/customers",
                           {"name": "X", "email": "x@x.example", "region": "UK", "tax_exempt": "yes"})
        self.assertEqual((status, body["error"]["field"]), (400, "tax_exempt"))

    def test_show(self):
        status, body = api(self.service, "GET", f"/customers/{self.customers['acme'].id}")
        self.assertEqual((status, body["name"]), (200, "Acme Trading"))

    def test_show_missing(self):
        status, body = api(self.service, "GET", "/customers/cus_0404")
        self.assertEqual((status, body["error"]["code"]), (404, "not_found"))

    def test_statement(self):
        invoice = issued(self.service, self.customers["acme"], [{"sku": "LAMP-LED", "quantity": 1}])
        status, body = api(self.service, "GET", f"/customers/{self.customers['acme'].id}/statement",
                           query={"from": "2026-11-01", "to": "2026-11-30"})
        self.assertEqual(status, 200)
        self.assertEqual(body["lines"][0]["reference"], invoice.number)
        self.assertEqual(body["closing_balance"], "45.94")

    def test_statement_bad_range(self):
        status, body = api(self.service, "GET", f"/customers/{self.customers['acme'].id}/statement",
                           query={"from": "2026-11-30", "to": "2026-11-01"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_range"))


class ProductApiTest(unittest.TestCase):
    def setUp(self):
        self.service, _ = seeded()

    def test_list(self):
        status, body = api(self.service, "GET", "/products")
        self.assertEqual((status, len(body["products"])), (200, 12))

    def test_create(self):
        status, body = api(self.service, "POST", "/products",
                           {"sku": "MUG-1", "name": "Mug", "unit_price": "6.5", "tax_category": "standard"})
        self.assertEqual((status, body["unit_price"]), (201, "6.50"))

    def test_duplicate_sku(self):
        status, body = api(self.service, "POST", "/products", {"sku": "DESK-OAK", "name": "Desk", "unit_price": "1"})
        self.assertEqual((status, body["error"]["code"]), (409, "conflict"))

    def test_float_price_rejected(self):
        status, body = api(self.service, "POST", "/products", {"sku": "MUG-2", "name": "Mug", "unit_price": 6.5})
        self.assertEqual((status, body["error"]["field"]), (400, "unit_price"))

    def test_bad_category(self):
        status, body = api(self.service, "POST", "/products",
                           {"sku": "MUG-3", "name": "Mug", "unit_price": "1", "tax_category": "luxury"})
        self.assertEqual((status, body["error"]["code"]), (400, "unknown_category"))


class RoutingTest(unittest.TestCase):
    def setUp(self):
        self.service, _ = seeded()

    def test_unknown_path(self):
        self.assertEqual(api(self.service, "GET", "/nope")[0], 404)

    def test_wrong_method(self):
        self.assertEqual(api(self.service, "DELETE", "/products")[0], 405)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_invoices.py <<'EOF'
import unittest

from tests.helpers import api, seeded

INVOICE_FIELDS = ["balance_due", "customer_id", "discount", "due_date", "id", "issue_date", "lines", "number",
                  "status", "subtotal", "tax", "total"]
LINE_FIELDS = ["amount", "description", "position", "quantity", "sku", "tax", "tax_rate", "unit_price"]


class InvoiceApiTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.acme = self.customers["acme"].id

    def create(self, lines=None, **extra):
        body = {"customer_id": self.acme, "lines": lines or [{"sku": "DESK-OAK", "quantity": 1}], **extra}
        return api(self.service, "POST", "/invoices", body)

    def test_create(self):
        status, body = self.create()
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), INVOICE_FIELDS)
        self.assertEqual(sorted(body["lines"][0]), LINE_FIELDS)

    def test_amounts_are_strings(self):
        _, body = self.create()
        self.assertEqual((body["subtotal"], body["tax"], body["total"]), ("349.00", "52.35", "401.35"))
        self.assertEqual(body["lines"][0]["tax_rate"], "0.15")

    def test_draft_has_null_dates_and_number(self):
        _, body = self.create()
        self.assertEqual((body["number"], body["issue_date"], body["due_date"]), (None, None, None))

    def test_draft_balance_is_zero(self):
        _, body = self.create()
        self.assertEqual(body["balance_due"], "0.00")

    def test_with_discount(self):
        _, body = self.create(discount_code="WELCOME10")
        self.assertEqual((body["discount"], body["total"]), ("34.90", "361.22"))

    def test_bad_discount(self):
        status, body = self.create(discount_code="NOPE")
        self.assertEqual((status, body["error"]["code"]), (400, "unknown_discount"))

    def test_missing_customer(self):
        status, body = api(self.service, "POST", "/invoices", {"lines": []})
        self.assertEqual((status, body["error"]["field"]), (400, "customer_id"))

    def test_lines_must_be_list(self):
        status, body = api(self.service, "POST", "/invoices", {"customer_id": self.acme, "lines": "DESK-OAK"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_lines"))

    def test_line_missing_quantity(self):
        status, body = self.create(lines=[{"sku": "DESK-OAK"}])
        self.assertEqual((status, body["error"]["field"]), (400, "quantity"))

    def test_issue(self):
        _, draft = self.create()
        status, body = api(self.service, "POST", f"/invoices/{draft['id']}/issue")
        self.assertEqual((status, body["status"], body["number"]), (200, "issued", "INV-000001"))
        self.assertEqual(body["balance_due"], "401.35")

    def test_issue_twice_conflicts(self):
        _, draft = self.create()
        api(self.service, "POST", f"/invoices/{draft['id']}/issue")
        status, body = api(self.service, "POST", f"/invoices/{draft['id']}/issue")
        self.assertEqual((status, body["error"]["code"]), (409, "bad_transition"))

    def test_void(self):
        _, draft = self.create()
        status, body = api(self.service, "POST", f"/invoices/{draft['id']}/void")
        self.assertEqual((status, body["status"]), (200, "void"))

    def test_show(self):
        _, draft = self.create()
        status, body = api(self.service, "GET", f"/invoices/{draft['id']}")
        self.assertEqual((status, body), (200, draft))

    def test_show_missing(self):
        self.assertEqual(api(self.service, "GET", "/invoices/inv_0404")[0], 404)

    def test_index_by_status(self):
        _, first = self.create()
        self.create()
        api(self.service, "POST", f"/invoices/{first['id']}/issue")
        _, body = api(self.service, "GET", "/invoices", query={"status": "issued"})
        self.assertEqual([i["id"] for i in body["invoices"]], [first["id"]])

    def test_index_all(self):
        self.create()
        self.create()
        _, body = api(self.service, "GET", "/invoices")
        self.assertEqual(len(body["invoices"]), 2)

    def test_index_bad_status(self):
        status, body = api(self.service, "GET", "/invoices", query={"status": "late"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_status"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_payments.py <<'EOF'
import unittest

from billing.payments.gateway import GatewayDeclined, GatewayTimeout
from tests.helpers import api, issued, seeded
from tests.test_gateway import FakeTransport

PAYMENT_FIELDS = ["amount", "id", "invoice_id", "method", "received_on", "reference"]


class PaymentApiTest(unittest.TestCase):
    def setUp(self):
        self.transport = FakeTransport()
        self.service, self.customers = seeded(gateway_transport=self.transport)
        self.invoice = issued(self.service, self.customers["hooli"], [{"sku": "SERVICE-HR", "quantity": 2}])
        self.path = f"/invoices/{self.invoice.id}"

    def test_invoice_total(self):
        self.assertEqual(str(self.invoice.total), "141.54")

    def test_record(self):
        status, body = api(self.service, "POST", f"{self.path}/payments", {"amount": "41.54", "method": "cash"})
        self.assertEqual(status, 201)
        self.assertEqual(sorted(body), PAYMENT_FIELDS)
        self.assertEqual(body["amount"], "41.54")

    def test_balance_after_payment(self):
        api(self.service, "POST", f"{self.path}/payments", {"amount": "41.54", "method": "cash"})
        _, body = api(self.service, "GET", self.path)
        self.assertEqual(body["balance_due"], "100.00")

    def test_overpayment(self):
        status, body = api(self.service, "POST", f"{self.path}/payments", {"amount": "200", "method": "cash"})
        self.assertEqual((status, body["error"]["code"]), (400, "overpayment"))

    def test_idempotent_replay(self):
        body = {"amount": "10.00", "method": "bank_transfer", "idempotency_key": "abc"}
        _, first = api(self.service, "POST", f"{self.path}/payments", body)
        _, second = api(self.service, "POST", f"{self.path}/payments", body)
        self.assertEqual(first["id"], second["id"])

    def test_card_payment(self):
        status, body = api(self.service, "POST", f"{self.path}/card-payments",
                           {"amount": "141.54", "card_token": "tok_visa", "idempotency_key": "card-1"})
        self.assertEqual((status, body["method"], body["reference"]), (201, "card", "ch_001"))
        _, invoice = api(self.service, "GET", self.path)
        self.assertEqual(invoice["status"], "paid")

    def test_card_retry_after_timeout(self):
        self.transport.failures = [GatewayTimeout()]
        status, body = api(self.service, "POST", f"{self.path}/card-payments",
                           {"amount": "41.54", "card_token": "tok_visa", "idempotency_key": "card-2"})
        self.assertEqual((status, body["reference"]), (201, "ch_002"))

    def test_card_declined(self):
        self.transport.failures = [GatewayDeclined("insufficient_funds")]
        status, body = api(self.service, "POST", f"{self.path}/card-payments",
                           {"amount": "41.54", "card_token": "tok_visa", "idempotency_key": "card-3"})
        self.assertEqual((status, body["error"]["code"]), (402, "card_declined"))

    def test_card_gateway_down(self):
        self.transport.failures = [GatewayTimeout()] * 3
        status, body = api(self.service, "POST", f"{self.path}/card-payments",
                           {"amount": "41.54", "card_token": "tok_visa", "idempotency_key": "card-4"})
        self.assertEqual(status, 504)

    def test_card_needs_key(self):
        status, body = api(self.service, "POST", f"{self.path}/card-payments",
                           {"amount": "41.54", "card_token": "tok_visa"})
        self.assertEqual((status, body["error"]["field"]), (400, "idempotency_key"))

    def test_credit_note(self):
        status, body = api(self.service, "POST", f"{self.path}/credit-notes", {"amount": "11.54", "reason": "goodwill"})
        self.assertEqual((status, body["number"], body["amount"]), (201, "CN-000001", "11.54"))

    def test_credit_note_bad_reason(self):
        status, body = api(self.service, "POST", f"{self.path}/credit-notes", {"amount": "1", "reason": "x"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_reason"))

    def test_lump_sum(self):
        status, body = api(self.service, "POST", f"/customers/{self.customers['hooli'].id}/payments",
                           {"amount": "141.54", "method": "bank_transfer"})
        self.assertEqual((status, len(body["payments"])), (201, 1))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_api_reports.py <<'EOF'
import unittest

from tests.helpers import api, d, issued, seeded


class ReportApiTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded(d("2026-09-01"))
        self.sept = issued(self.service, self.customers["acme"], [{"sku": "DESK-OAK", "quantity": 1}])
        self.service.clock.advance(45)
        self.oct = issued(self.service, self.customers["globex"], [{"sku": "LAMP-LED", "quantity": 3}])

    def test_revenue(self):
        status, body = api(self.service, "GET", "/reports/revenue", query={"from": "2026-09-01", "to": "2026-10-31"})
        self.assertEqual(status, 200)
        self.assertEqual(sorted(body), ["from", "months", "to", "total"])
        self.assertEqual([m["month"] for m in body["months"]], ["2026-09", "2026-10"])
        self.assertEqual(sorted(body["months"][0]), ["discount", "invoices", "month", "subtotal", "tax", "total"])

    def test_revenue_total(self):
        _, body = api(self.service, "GET", "/reports/revenue", query={"from": "2026-09-01", "to": "2026-10-31"})
        self.assertEqual(body["total"], "545.17")

    def test_revenue_needs_dates(self):
        status, body = api(self.service, "GET", "/reports/revenue", query={"from": "2026-09-01"})
        self.assertEqual((status, body["error"]["field"]), (400, "to"))

    def test_revenue_bad_date(self):
        status, body = api(self.service, "GET", "/reports/revenue", query={"from": "01/09/2026", "to": "2026-10-31"})
        self.assertEqual((status, body["error"]["code"]), (400, "bad_date"))

    def test_aging_defaults_to_today(self):
        _, body = api(self.service, "GET", "/reports/aging")
        self.assertEqual(body["as_of"], "2026-10-16")
        self.assertEqual(body["totals"]["1-30"], "401.35")

    def test_aging_rows(self):
        _, body = api(self.service, "GET", "/reports/aging", query={"as_of": "2026-12-31"})
        self.assertEqual({r["invoice"]: r["bucket"] for r in body["invoices"]},
                         {self.sept.number: "90+", self.oct.number: "31-60"})

    def test_tax(self):
        _, body = api(self.service, "GET", "/reports/tax", query={"from": "2026-09-01", "to": "2026-10-31"})
        self.assertEqual(body["rows"], [{"region": "UK", "rate": "0.20", "net": "119.85", "tax": "23.97"},
                                        {"region": "ZA", "rate": "0.15", "net": "349.00", "tax": "52.35"}])

    def test_dunning(self):
        self.service.clock.advance(50)
        _, body = api(self.service, "POST", "/dunning/run")
        self.assertEqual(body["sent"], [f"{self.sept.id}:30", f"{self.oct.id}:14"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_builder.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import NotFound, ValidationError
from billing.repos import invoices
from tests.helpers import seeded


class BuildDraftTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()

    def draft(self, customer, items, **kwargs):
        return self.service.create_invoice(self.customers[customer].id, items, **kwargs)

    def test_single_line(self):
        invoice = self.draft("acme", [{"sku": "DESK-OAK", "quantity": 1}])
        self.assertEqual((invoice.subtotal, invoice.tax, invoice.total),
                         (Decimal("349.00"), Decimal("52.35"), Decimal("401.35")))

    def test_draft_has_no_number(self):
        invoice = self.draft("acme", [{"sku": "DESK-OAK", "quantity": 1}])
        self.assertIsNone(invoice.number)
        self.assertEqual(invoice.status, "draft")

    def test_lines_are_numbered_from_one(self):
        invoice = self.draft("globex", [{"sku": "PEN-BLUE", "quantity": 2}, {"sku": "LAMP-LED", "quantity": 1}])
        self.assertEqual([l.position for l in invoice.lines], [1, 2])

    def test_line_amount_is_price_times_quantity(self):
        invoice = self.draft("globex", [{"sku": "CHAIR-ERG", "quantity": 3}])
        self.assertEqual(invoice.lines[0].amount, Decimal("689.97"))

    def test_reduced_rate_line(self):
        invoice = self.draft("globex", [{"sku": "PAPER-A4", "quantity": 10}])
        self.assertEqual(invoice.lines[0].tax_rate, Decimal("0.05"))
        self.assertEqual(invoice.tax, Decimal("2.74"))  # 2.745 rounds half-even

    def test_zero_rated_line(self):
        invoice = self.draft("initech", [{"sku": "BOOK-TAX", "quantity": 2}])
        self.assertEqual(invoice.tax, Decimal("0.00"))

    def test_percent_discount_reduces_tax_base(self):
        invoice = self.draft("acme", [{"sku": "DESK-OAK", "quantity": 2}, {"sku": "PAPER-A4", "quantity": 3}],
                             discount_code="WELCOME10")
        self.assertEqual(invoice.discount, Decimal("71.45"))
        self.assertEqual(invoice.tax, Decimal("96.45"))
        self.assertEqual(invoice.total, Decimal("739.47"))

    def test_fixed_discount(self):
        invoice = self.draft("hooli", [{"sku": "MONITOR-27", "quantity": 4}], discount_code="BULK100")
        self.assertEqual(invoice.discount, Decimal("100.00"))
        self.assertEqual(invoice.tax, Decimal("93.72"))
        self.assertEqual(invoice.total, Decimal("1149.72"))

    def test_saved_draft_round_trips(self):
        invoice = self.draft("initech", [{"sku": "MONITOR-27", "quantity": 2}])
        self.assertEqual(invoices.get(self.service.conn, invoice.id), invoice)

    def test_no_lines(self):
        with self.assertRaises(ValidationError) as caught:
            self.draft("acme", [])
        self.assertEqual(caught.exception.code, "no_lines")

    def test_zero_quantity(self):
        with self.assertRaises(ValidationError) as caught:
            self.draft("acme", [{"sku": "DESK-OAK", "quantity": 0}])
        self.assertEqual(caught.exception.code, "bad_quantity")

    def test_string_quantity(self):
        with self.assertRaises(ValidationError):
            self.draft("acme", [{"sku": "DESK-OAK", "quantity": "2"}])

    def test_too_many_lines(self):
        with self.assertRaises(ValidationError) as caught:
            self.draft("acme", [{"sku": "PEN-BLUE", "quantity": 1}] * 51)
        self.assertEqual(caught.exception.code, "too_many_lines")

    def test_unknown_sku(self):
        with self.assertRaises(NotFound):
            self.draft("acme", [{"sku": "NOPE", "quantity": 1}])

    def test_unknown_customer(self):
        with self.assertRaises(NotFound):
            self.service.create_invoice("cus_0404", [{"sku": "DESK-OAK", "quantity": 1}])

    def test_inactive_product(self):
        from billing.repos import products
        products.deactivate(self.service.conn, "BIN-RECYC")
        with self.assertRaises(ValidationError) as caught:
            self.draft("acme", [{"sku": "BIN-RECYC", "quantity": 1}])
        self.assertEqual(caught.exception.code, "inactive_product")

    def test_failed_draft_leaves_nothing_behind(self):
        with self.assertRaises(NotFound):
            self.draft("acme", [{"sku": "DESK-OAK", "quantity": 1}, {"sku": "NOPE", "quantity": 1}])
        self.assertEqual(invoices.list_by_status(self.service.conn), [])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_cli.py <<'EOF'
import json
import os
import subprocess
import sys
import tempfile
import unittest

from billing import cli


class CliTest(unittest.TestCase):
    """Runs the real entry point in a subprocess against a temporary database file."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.tmp.name, "billing.db")
        self.run_cli("seed")

    def tearDown(self):
        self.tmp.cleanup()

    def run_cli(self, *args, on="2026-11-02"):
        env = {**os.environ, "BILLING_LOG_LEVEL": "WARNING"}
        return subprocess.run([sys.executable, "-m", "billing", "--db", self.db, "--on", on, *args],
                              capture_output=True, text=True, env=env)

    def json_of(self, *args, **kwargs):
        done = self.run_cli(*args, **kwargs)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def test_exit_code_constants(self):
        self.assertEqual((cli.EXIT_OK, cli.EXIT_ERROR, cli.EXIT_VALIDATION, cli.EXIT_NOT_FOUND, cli.EXIT_CONFLICT),
                         (0, 1, 2, 3, 4))

    def test_create_and_issue(self):
        draft = self.json_of("create-invoice", "--customer", "cus_0001", "--line", "DESK-OAK:2")
        self.assertEqual(draft["total"], "802.70")
        issued = self.json_of("issue", draft["id"])
        self.assertEqual(issued["number"], "INV-000001")

    def test_validation_error_exit_code(self):
        done = self.run_cli("create-invoice", "--customer", "cus_0001", "--line", "DESK-OAK:0")
        self.assertEqual(done.returncode, 2)
        self.assertIn("quantity", done.stderr)

    def test_bad_line_syntax(self):
        done = self.run_cli("create-invoice", "--customer", "cus_0001", "--line", "DESK-OAK")
        self.assertEqual(done.returncode, 2)

    def test_not_found_exit_code(self):
        done = self.run_cli("issue", "inv_0404")
        self.assertEqual(done.returncode, 3)

    def test_conflict_exit_code(self):
        draft = self.json_of("create-invoice", "--customer", "cus_0002", "--line", "PEN-BLUE:1")
        self.json_of("issue", draft["id"])
        self.assertEqual(self.run_cli("issue", draft["id"]).returncode, 4)

    def test_pay(self):
        draft = self.json_of("create-invoice", "--customer", "cus_0002", "--line", "PEN-BLUE:1")
        self.json_of("issue", draft["id"])
        payment = self.json_of("pay", draft["id"], "8.70", "--method", "cash")
        self.assertEqual(payment["amount"], "8.70")

    def test_revenue_report(self):
        draft = self.json_of("create-invoice", "--customer", "cus_0001", "--line", "LAMP-LED:1")
        self.json_of("issue", draft["id"])
        done = self.run_cli("report", "revenue", "--from", "2026-11-01", "--to", "2026-11-30")
        self.assertEqual(done.stdout.split(), ["2026-11", "1", "$45.94"])

    def test_report_needs_range(self):
        self.assertEqual(self.run_cli("report", "revenue").returncode, 2)

    def test_csv_export(self):
        draft = self.json_of("create-invoice", "--customer", "cus_0001", "--line", "LAMP-LED:1")
        self.json_of("issue", draft["id"])
        done = self.run_cli("export", "csv", "--from", "2026-11-01", "--to", "2026-11-30")
        self.assertTrue(done.stdout.startswith("number,customer_id,customer_name,"))

    def test_argparse_error_is_validation_exit_code(self):
        self.assertEqual(self.run_cli("report", "profit").returncode, 2)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_credit_notes.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import ValidationError
from billing.payments.balance import amount_credited, balance_due
from tests.helpers import issued, seeded


class CreditNoteTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.invoice = issued(self.service, self.customers["initech"], [{"sku": "MONITOR-27", "quantity": 1}])

    def credit(self, amount, reason="goodwill"):
        return self.service.issue_credit_note(self.invoice.id, amount, reason=reason)

    def balance(self):
        return balance_due(self.service.conn, self.service.get_invoice(self.invoice.id))

    def test_total(self):
        self.assertEqual(self.invoice.total, Decimal("343.91"))

    def test_numbered(self):
        self.assertEqual(self.credit("10.00").number, "CN-000001")

    def test_reduces_balance(self):
        self.credit("43.91")
        self.assertEqual(self.balance(), Decimal("300.00"))

    def test_amount_credited(self):
        self.credit("10.00")
        self.credit("5.00", reason="pricing_error")
        self.assertEqual(amount_credited(self.service.conn, self.invoice.id), Decimal("15.00"))

    def test_full_credit_settles(self):
        self.credit("343.91", reason="returned_goods")
        self.assertEqual(self.service.get_invoice(self.invoice.id).status, "paid")

    def test_over_credit_rejected(self):
        with self.assertRaises(ValidationError) as caught:
            self.credit("400.00")
        self.assertEqual(caught.exception.code, "over_credit")

    def test_credit_after_payment_limited_to_balance(self):
        self.service.record_payment(self.invoice.id, "300.00", method="cash")
        with self.assertRaises(ValidationError):
            self.credit("50.00")
        self.credit("43.91")
        self.assertEqual(self.balance(), Decimal("0.00"))

    def test_unknown_reason(self):
        with self.assertRaises(ValidationError) as caught:
            self.credit("1.00", reason="because")
        self.assertEqual(caught.exception.code, "bad_reason")

    def test_draft_not_creditable(self):
        draft = self.service.create_invoice(self.customers["acme"].id, [{"sku": "PEN-BLUE", "quantity": 1}])
        with self.assertRaises(ValidationError) as caught:
            self.service.issue_credit_note(draft.id, "1.00", reason="goodwill")
        self.assertEqual(caught.exception.code, "not_creditable")

    def test_non_positive(self):
        with self.assertRaises(ValidationError):
            self.credit("0.00")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_discounts.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import ValidationError
from billing.invoicing import discounts
from tests.helpers import d


class LookupTest(unittest.TestCase):
    def test_known_code(self):
        self.assertEqual(discounts.lookup("WELCOME10", d("2026-06-01")).kind, "percent")

    def test_case_insensitive(self):
        self.assertEqual(discounts.lookup("welcome10", d("2026-06-01")).code, "WELCOME10")

    def test_unknown_code(self):
        with self.assertRaises(ValidationError) as caught:
            discounts.lookup("FREE", d("2026-06-01"))
        self.assertEqual(caught.exception.code, "unknown_discount")

    def test_before_valid_from(self):
        with self.assertRaises(ValidationError) as caught:
            discounts.lookup("SPRING25", d("2026-02-28"))
        self.assertEqual(caught.exception.code, "expired_discount")

    def test_after_valid_to(self):
        with self.assertRaises(ValidationError):
            discounts.lookup("SPRING25", d("2026-06-01"))

    def test_valid_on_last_day(self):
        self.assertEqual(discounts.lookup("SPRING25", d("2026-05-31")).code, "SPRING25")


class AmountTest(unittest.TestCase):
    def test_percent(self):
        rule = discounts.CODES["WELCOME10"]
        self.assertEqual(discounts.discount_amount(rule, Decimal("714.47")), Decimal("71.45"))

    def test_fixed(self):
        rule = discounts.CODES["SPRING25"]
        self.assertEqual(discounts.discount_amount(rule, Decimal("150.00")), Decimal("25.00"))

    def test_fixed_needs_minimum(self):
        rule = discounts.CODES["SPRING25"]
        with self.assertRaises(ValidationError) as caught:
            discounts.discount_amount(rule, Decimal("99.99"))
        self.assertEqual(caught.exception.code, "discount_minimum")

    def test_bulk_minimum(self):
        rule = discounts.CODES["BULK100"]
        self.assertEqual(discounts.discount_amount(rule, Decimal("1000.00")), Decimal("100.00"))

    def test_spread_proportional(self):
        self.assertEqual(discounts.spread(Decimal("10.00"), [Decimal("75.00"), Decimal("25.00")]),
                         [Decimal("7.50"), Decimal("2.50")])

    def test_spread_keeps_total(self):
        parts = discounts.spread(Decimal("25.00"), [Decimal("39.95"), Decimal("7.25"), Decimal("65.00")])
        self.assertEqual(sum(parts), Decimal("25.00"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_export.py <<'EOF'
import csv
import io
import json
import unittest
from decimal import Decimal

from billing.export import csv_export, json_export
from billing.export.formatting import format_date, format_money, format_plain
from tests.helpers import d, issued, seeded


class FormattingTest(unittest.TestCase):
    def test_plain(self):
        self.assertEqual(format_plain(Decimal("1234.5")), "1234.50")

    def test_plain_rounds(self):
        self.assertEqual(format_plain(Decimal("0.125")), "0.12")

    def test_money(self):
        self.assertEqual(format_money(Decimal("1234.5")), "$1,234.50")

    def test_money_negative(self):
        self.assertEqual(format_money(Decimal("-12")), "-$12.00")

    def test_money_millions(self):
        self.assertEqual(format_money(Decimal("1234567.891")), "$1,234,567.89")

    def test_date(self):
        self.assertEqual(format_date(d("2026-01-05")), "2026-01-05")

    def test_no_date(self):
        self.assertEqual(format_date(None), "")


class CsvExportTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.first = issued(self.service, self.customers["acme"], [{"sku": "DESK-OAK", "quantity": 1}])
        self.second = issued(self.service, self.customers["globex"], [{"sku": "PAPER-A4", "quantity": 10}],
                             discount_code="LOYAL5")
        self.service.record_payment(self.first.id, "1.35", method="cash")

    def rows(self):
        text = csv_export.export_invoices_csv(self.service.conn, d("2026-11-01"), d("2026-11-30"))
        return list(csv.reader(io.StringIO(text)))

    def test_header(self):
        self.assertEqual(self.rows()[0], list(csv_export.COLUMNS))

    def test_column_order_is_stable(self):
        self.assertEqual(csv_export.COLUMNS[:3], ("number", "customer_id", "customer_name"))
        self.assertEqual(csv_export.COLUMNS[-1], "balance")

    def test_one_row_per_invoice(self):
        self.assertEqual([r[0] for r in self.rows()[1:]], ["INV-000001", "INV-000002"])

    def test_amounts_plain(self):
        row = dict(zip(csv_export.COLUMNS, self.rows()[1]))
        self.assertEqual((row["subtotal"], row["tax"], row["total"]), ("349.00", "52.35", "401.35"))

    def test_balance_after_payment(self):
        row = dict(zip(csv_export.COLUMNS, self.rows()[1]))
        self.assertEqual(row["balance"], "400.00")

    def test_discount_column(self):
        row = dict(zip(csv_export.COLUMNS, self.rows()[2]))
        self.assertEqual(row["discount"], "2.74")

    def test_customer_name(self):
        self.assertEqual(self.rows()[2][2], "Globex Ltd")


class JsonExportTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        issued(self.service, self.customers["hooli"], [{"sku": "SERVICE-HR", "quantity": 3}])

    def test_documents(self):
        docs = json.loads(json_export.export_invoices_json(self.service.conn, d("2026-11-01"), d("2026-11-30")))
        self.assertEqual(len(docs), 1)
        self.assertEqual(docs[0]["total"], "212.31")

    def test_same_fields_as_api(self):
        docs = json.loads(json_export.export_invoices_json(self.service.conn, d("2026-11-01"), d("2026-11-30")))
        self.assertEqual(sorted(docs[0]), sorted(["id", "number", "customer_id", "status", "issue_date", "due_date",
                                                  "lines", "subtotal", "discount", "tax", "total", "balance_due"]))


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_gateway.py <<'EOF'
import unittest
from decimal import Decimal

from billing.payments import gateway
from billing.payments.gateway import GatewayDeclined, GatewayTimeout, RetryPolicy


class FakeTransport:
    """Fails with the queued exceptions, then answers with a reference."""

    def __init__(self, *failures):
        self.failures = list(failures)
        self.requests = []

    def __call__(self, request):
        self.requests.append(request)
        if self.failures:
            raise self.failures.pop(0)
        return f"ch_{len(self.requests):03d}"


class ChargeTest(unittest.TestCase):
    def charge(self, transport, **kwargs):
        return gateway.charge(transport, card_token="tok_visa", amount=Decimal("10.00"), idempotency_key="k-1",
                              **kwargs)

    def test_first_attempt(self):
        result = self.charge(FakeTransport())
        self.assertEqual((result.reference, result.attempts), ("ch_001", 1))

    def test_retries_timeout(self):
        transport = FakeTransport(GatewayTimeout())
        self.assertEqual(self.charge(transport).attempts, 2)

    def test_retry_sends_same_key(self):
        transport = FakeTransport(GatewayTimeout(), GatewayTimeout())
        self.charge(transport)
        self.assertEqual({r["idempotency_key"] for r in transport.requests}, {"k-1"})

    def test_gives_up_after_max_attempts(self):
        transport = FakeTransport(GatewayTimeout(), GatewayTimeout(), GatewayTimeout())
        with self.assertRaises(GatewayTimeout):
            self.charge(transport)
        self.assertEqual(len(transport.requests), 3)

    def test_decline_not_retried(self):
        transport = FakeTransport(GatewayDeclined("insufficient_funds"))
        with self.assertRaises(GatewayDeclined):
            self.charge(transport)
        self.assertEqual(len(transport.requests), 1)

    def test_backoff_schedule(self):
        slept = []
        self.charge(FakeTransport(GatewayTimeout(), GatewayTimeout()), sleep=slept.append)
        self.assertEqual(slept, [0.5, 1.0])

    def test_custom_policy(self):
        transport = FakeTransport(GatewayTimeout())
        with self.assertRaises(GatewayTimeout):
            self.charge(transport, policy=RetryPolicy(max_attempts=1))

    def test_amount_sent_as_string(self):
        transport = FakeTransport()
        self.charge(transport)
        self.assertEqual(transport.requests[0]["amount"], "10.00")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_lifecycle.py <<'EOF'
import unittest

from billing.errors import Conflict
from tests.helpers import d, seeded

ITEMS = [{"sku": "LAMP-LED", "quantity": 2}]


class LifecycleTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.draft = self.service.create_invoice(self.customers["acme"].id, ITEMS)

    def test_issue_assigns_number(self):
        self.assertEqual(self.service.issue_invoice(self.draft.id).number, "INV-000001")

    def test_numbers_are_sequential(self):
        self.service.issue_invoice(self.draft.id)
        other = self.service.create_invoice(self.customers["globex"].id, ITEMS)
        self.assertEqual(self.service.issue_invoice(other.id).number, "INV-000002")

    def test_issue_sets_dates(self):
        invoice = self.service.issue_invoice(self.draft.id)
        self.assertEqual((invoice.issue_date, invoice.due_date), (d("2026-11-02"), d("2026-12-02")))

    def test_issue_uses_terms_from_settings(self):
        from dataclasses import replace
        self.service.settings = replace(self.service.settings, payment_terms_days=14)
        self.assertEqual(self.service.issue_invoice(self.draft.id).due_date, d("2026-11-16"))

    def test_cannot_issue_twice(self):
        self.service.issue_invoice(self.draft.id)
        with self.assertRaises(Conflict) as caught:
            self.service.issue_invoice(self.draft.id)
        self.assertEqual(caught.exception.code, "bad_transition")

    def test_void_draft(self):
        self.assertEqual(self.service.void_invoice(self.draft.id).status, "void")

    def test_void_issued_without_payments(self):
        self.service.issue_invoice(self.draft.id)
        self.assertEqual(self.service.void_invoice(self.draft.id).status, "void")

    def test_cannot_void_with_payments(self):
        invoice = self.service.issue_invoice(self.draft.id)
        self.service.record_payment(invoice.id, "10.00", method="cash")
        with self.assertRaises(Conflict) as caught:
            self.service.void_invoice(invoice.id)
        self.assertEqual(caught.exception.code, "has_payments")

    def test_cannot_issue_void(self):
        self.service.void_invoice(self.draft.id)
        with self.assertRaises(Conflict):
            self.service.issue_invoice(self.draft.id)

    def test_void_keeps_no_number(self):
        self.assertIsNone(self.service.void_invoice(self.draft.id).number)

    def test_paid_is_final(self):
        invoice = self.service.issue_invoice(self.draft.id)
        self.service.record_payment(invoice.id, str(invoice.total), method="cash")
        with self.assertRaises(Conflict):
            self.service.void_invoice(invoice.id)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_money.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import ValidationError
from billing.money import allocate, is_positive, percent_of, quantize, to_decimal, total


class ToDecimalTest(unittest.TestCase):
    def test_accepts_string(self):
        self.assertEqual(to_decimal("12.50"), Decimal("12.50"))

    def test_accepts_int(self):
        self.assertEqual(to_decimal(7), Decimal("7"))

    def test_accepts_decimal(self):
        self.assertEqual(to_decimal(Decimal("1.1")), Decimal("1.1"))

    def test_strips_whitespace(self):
        self.assertEqual(to_decimal(" 3.00 "), Decimal("3.00"))

    def test_rejects_float(self):
        with self.assertRaises(ValidationError):
            to_decimal(1.5)

    def test_rejects_bool(self):
        with self.assertRaises(ValidationError):
            to_decimal(True)

    def test_rejects_garbage(self):
        with self.assertRaises(ValidationError) as caught:
            to_decimal("12,50", "price")
        self.assertEqual(caught.exception.field, "price")

    def test_rejects_infinity(self):
        with self.assertRaises(ValidationError):
            to_decimal("Infinity")


class QuantizeTest(unittest.TestCase):
    def test_rounds_half_even_down(self):
        self.assertEqual(quantize("2.345"), Decimal("2.34"))

    def test_rounds_half_even_up(self):
        self.assertEqual(quantize("2.355"), Decimal("2.36"))

    def test_rounds_above_half(self):
        self.assertEqual(quantize("2.3451"), Decimal("2.35"))

    def test_pads_to_two_places(self):
        self.assertEqual(str(quantize("4")), "4.00")

    def test_other_places(self):
        self.assertEqual(quantize("2.5", places=0), Decimal("2"))

    def test_negative(self):
        self.assertEqual(quantize("-1.005"), Decimal("-1.00"))


class ArithmeticTest(unittest.TestCase):
    def test_total_of_empty_is_zero(self):
        self.assertEqual(total([]), Decimal("0.00"))

    def test_total(self):
        self.assertEqual(total(["1.10", "2.20", 3]), Decimal("6.30"))

    def test_percent_of(self):
        self.assertEqual(percent_of("100.00", "0.15"), Decimal("15.00"))

    def test_percent_of_rounds(self):
        self.assertEqual(percent_of("10.05", "0.08875"), Decimal("0.89"))

    def test_is_positive(self):
        self.assertTrue(is_positive("0.01"))
        self.assertFalse(is_positive("0"))


class AllocateTest(unittest.TestCase):
    def test_even_split(self):
        self.assertEqual(allocate("10.00", [1, 1]), [Decimal("5.00"), Decimal("5.00")])

    def test_parts_sum_to_amount(self):
        parts = allocate("10.00", [1, 1, 1])
        self.assertEqual(sum(parts), Decimal("10.00"))

    def test_remainder_goes_to_largest_fraction(self):
        self.assertEqual(allocate("10.00", [1, 1, 1]), [Decimal("3.34"), Decimal("3.33"), Decimal("3.33")])

    def test_proportional(self):
        self.assertEqual(allocate("30.00", ["100", "200"]), [Decimal("10.00"), Decimal("20.00")])

    def test_zero_weights(self):
        self.assertEqual(allocate("5.00", [0, 0]), [Decimal("0.00"), Decimal("0.00")])

    def test_no_weights(self):
        self.assertEqual(allocate("5.00", []), [])

    def test_uneven_weights_sum(self):
        parts = allocate("71.45", ["698.00", "16.47"])
        self.assertEqual(sum(parts), Decimal("71.45"))
        self.assertEqual(parts, [Decimal("69.80"), Decimal("1.65")])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_notifications.py <<'EOF'
import unittest
from decimal import Decimal

from billing.notifications import dunning, outbox, templates
from tests.helpers import d, issued, seeded


class DueStageTest(unittest.TestCase):
    def test_not_yet(self):
        self.assertIsNone(dunning.due_stage(6, (7, 14, 30)))

    def test_first(self):
        self.assertEqual(dunning.due_stage(7, (7, 14, 30)), 7)

    def test_between(self):
        self.assertEqual(dunning.due_stage(20, (7, 14, 30)), 14)

    def test_last(self):
        self.assertEqual(dunning.due_stage(95, (7, 14, 30)), 30)


class TemplateTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.invoice = issued(self.service, self.customers["globex"], [{"sku": "DESK-OAK", "quantity": 3}])

    def test_reminder_subject(self):
        subject, _ = templates.reminder(14, customer=self.customers["globex"], invoice=self.invoice,
                                        balance=Decimal("1256.40"), company="Northwind")
        self.assertEqual(subject, "Second reminder: invoice INV-000001 is two weeks overdue")

    def test_reminder_body_shows_money(self):
        _, body = templates.reminder(7, customer=self.customers["globex"], invoice=self.invoice,
                                     balance=Decimal("1256.40"), company="Northwind")
        self.assertIn("$1,256.40 outstanding on invoice INV-000001", body)
        self.assertIn("due on 2026-12-02", body)


class DunningTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.invoice = issued(self.service, self.customers["globex"], [{"sku": "LAMP-LED", "quantity": 1}])

    def run_on(self, day):
        self.service.clock = type(self.service.clock)(d(day))
        return self.service.run_dunning()

    def test_nothing_before_first_stage(self):
        self.assertEqual(self.run_on("2026-12-08"), [])

    def test_first_reminder(self):
        self.assertEqual(self.run_on("2026-12-09"), [f"{self.invoice.id}:7"])

    def test_only_once_per_stage(self):
        self.run_on("2026-12-09")
        self.assertEqual(self.run_on("2026-12-10"), [])

    def test_next_stage(self):
        self.run_on("2026-12-09")
        self.assertEqual(self.run_on("2026-12-16"), [f"{self.invoice.id}:14"])

    def test_paid_invoice_skipped(self):
        self.service.record_payment(self.invoice.id, str(self.invoice.total), method="cash")
        self.assertEqual(self.run_on("2026-12-09"), [])

    def test_credited_invoice_skipped(self):
        self.service.issue_credit_note(self.invoice.id, str(self.invoice.total), reason="returned_goods")
        self.assertEqual(self.run_on("2026-12-09"), [])

    def test_reminder_goes_to_customer_email(self):
        self.run_on("2026-12-09")
        message = outbox.messages(self.service.conn, "reminder")[0]
        self.assertEqual(message["recipient"], "ap@globex.example")

    def test_reminder_shows_balance(self):
        self.service.record_payment(self.invoice.id, "10.00", method="cash")
        self.run_on("2026-12-09")
        message = outbox.messages(self.service.conn, "reminder")[0]
        self.assertIn("$37.94 outstanding", message["body"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_payments.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import ValidationError
from billing.notifications import outbox
from billing.payments.balance import balance_due
from tests.helpers import issued, seeded


class RecordPaymentTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.invoice = issued(self.service, self.customers["globex"], [{"sku": "CHAIR-ERG", "quantity": 2}])

    def pay(self, amount, **kwargs):
        kwargs.setdefault("method", "bank_transfer")
        return self.service.record_payment(self.invoice.id, amount, **kwargs)

    def test_total(self):
        self.assertEqual(self.invoice.total, Decimal("551.98"))

    def test_partial_payment_reduces_balance(self):
        self.pay("100.00")
        self.assertEqual(balance_due(self.service.conn, self.service.get_invoice(self.invoice.id)), Decimal("451.98"))

    def test_partial_payment_keeps_invoice_issued(self):
        self.pay("100.00")
        self.assertEqual(self.service.get_invoice(self.invoice.id).status, "issued")

    def test_full_payment_marks_paid(self):
        self.pay("551.98")
        self.assertEqual(self.service.get_invoice(self.invoice.id).status, "paid")

    def test_two_payments_settle(self):
        self.pay("500.00")
        self.pay("51.98")
        self.assertEqual(self.service.get_invoice(self.invoice.id).status, "paid")

    def test_overpayment_rejected(self):
        with self.assertRaises(ValidationError) as caught:
            self.pay("552.00")
        self.assertEqual(caught.exception.code, "overpayment")

    def test_zero_rejected(self):
        with self.assertRaises(ValidationError) as caught:
            self.pay("0")
        self.assertEqual(caught.exception.code, "bad_amount")

    def test_negative_rejected(self):
        with self.assertRaises(ValidationError):
            self.pay("-5.00")

    def test_unknown_method(self):
        with self.assertRaises(ValidationError) as caught:
            self.pay("5.00", method="cheque")
        self.assertEqual(caught.exception.code, "bad_method")

    def test_amount_rounded_to_cents(self):
        self.assertEqual(self.pay("10.005").amount, Decimal("10.00"))

    def test_draft_not_payable(self):
        draft = self.service.create_invoice(self.customers["acme"].id, [{"sku": "PEN-BLUE", "quantity": 1}])
        with self.assertRaises(ValidationError) as caught:
            self.service.record_payment(draft.id, "1.00", method="cash")
        self.assertEqual(caught.exception.code, "not_payable")

    def test_paid_not_payable(self):
        self.pay("551.98")
        with self.assertRaises(ValidationError):
            self.pay("1.00")

    def test_idempotency_key_replay_returns_first_payment(self):
        first = self.pay("100.00", idempotency_key="k-1")
        again = self.pay("100.00", idempotency_key="k-1")
        self.assertEqual(first, again)
        self.assertEqual(balance_due(self.service.conn, self.service.get_invoice(self.invoice.id)), Decimal("451.98"))

    def test_different_keys_are_different_payments(self):
        self.pay("100.00", idempotency_key="k-1")
        self.pay("100.00", idempotency_key="k-2")
        self.assertEqual(balance_due(self.service.conn, self.service.get_invoice(self.invoice.id)), Decimal("351.98"))

    def test_receipt_queued(self):
        payment = self.pay("100.00")
        receipts = outbox.messages(self.service.conn, "receipt")
        self.assertEqual(len(receipts), 1)
        self.assertEqual(receipts[0]["reference"], payment.id)
        self.assertIn("$100.00", receipts[0]["body"])


class LumpSumTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.acme = self.customers["acme"]
        self.first = issued(self.service, self.acme, [{"sku": "LAMP-LED", "quantity": 1}])
        self.service.clock.advance(5)
        self.second = issued(self.service, self.acme, [{"sku": "PEN-BLUE", "quantity": 4}])

    def test_oldest_first(self):
        paid = self.service.pay_lump_sum(self.acme.id, "50.00", method="bank_transfer")
        self.assertEqual([p.invoice_id for p in paid], [self.first.id, self.second.id])
        self.assertEqual(paid[0].amount, self.first.total)

    def test_settles_both(self):
        amount = self.first.total + self.second.total
        self.service.pay_lump_sum(self.acme.id, str(amount), method="bank_transfer")
        statuses = {self.service.get_invoice(i.id).status for i in (self.first, self.second)}
        self.assertEqual(statuses, {"paid"})

    def test_leftover_rejected_and_rolled_back(self):
        with self.assertRaises(ValidationError):
            self.service.pay_lump_sum(self.acme.id, "1000.00", method="bank_transfer")
        self.assertEqual(self.service.get_invoice(self.first.id).status, "issued")

    def test_non_positive_rejected(self):
        with self.assertRaises(ValidationError):
            self.service.pay_lump_sum(self.acme.id, "0", method="cash")


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_reports.py <<'EOF'
import unittest
from decimal import Decimal

from billing.reports import aging, revenue, statements, tax_summary
from tests.helpers import d, issued, seeded


class RevenueTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded(d("2026-10-30"))
        self.oct = issued(self.service, self.customers["acme"], [{"sku": "DESK-OAK", "quantity": 1}])
        self.service.clock.advance(3)
        self.nov = issued(self.service, self.customers["globex"], [{"sku": "LAMP-LED", "quantity": 2}])
        self.service.create_invoice(self.customers["initech"].id, [{"sku": "PEN-BLUE", "quantity": 1}])

    def report(self, start="2026-10-01", end="2026-11-30"):
        return revenue.revenue_by_month(self.service.conn, d(start), d(end))

    def test_one_row_per_month(self):
        self.assertEqual([r["month"] for r in self.report()], ["2026-10", "2026-11"])

    def test_drafts_excluded(self):
        self.assertEqual([r["invoices"] for r in self.report()], [1, 1])

    def test_totals(self):
        rows = self.report()
        self.assertEqual(rows[0]["total"], self.oct.total)
        self.assertEqual(rows[1]["total"], self.nov.total)

    def test_grand_total(self):
        self.assertEqual(revenue.grand_total(self.report()), self.oct.total + self.nov.total)

    def test_range_is_inclusive(self):
        self.assertEqual(len(self.report("2026-10-30", "2026-10-30")), 1)

    def test_void_excluded(self):
        self.service.void_invoice(self.nov.id)
        self.assertEqual([r["month"] for r in self.report()], ["2026-10"])

    def test_paid_included(self):
        self.service.record_payment(self.nov.id, str(self.nov.total), method="cash")
        self.assertEqual(self.report()[1]["invoices"], 1)

    def test_tax_column(self):
        self.assertEqual(self.report()[0]["tax"], Decimal("52.35"))


class AgingTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded(d("2026-08-01"))
        self.old = issued(self.service, self.customers["acme"], [{"sku": "LAMP-LED", "quantity": 1}])
        self.service.clock.advance(60)
        self.recent = issued(self.service, self.customers["hooli"], [{"sku": "PEN-BLUE", "quantity": 2}])

    def report(self, as_of):
        return aging.aging(self.service.conn, d(as_of))

    def test_bucket_names(self):
        self.assertEqual([b[0] for b in aging.BUCKETS], ["current", "1-30", "31-60", "61-90", "90+"])

    def test_bucket_for(self):
        self.assertEqual([aging.bucket_for(n) for n in (-3, 0, 1, 30, 31, 60, 61, 90, 91, 400)],
                         ["current", "current", "1-30", "1-30", "31-60", "31-60", "61-90", "61-90", "90+", "90+"])

    def test_buckets_by_days_past_due(self):
        report = self.report("2026-10-15")
        self.assertEqual({r["invoice"]: r["bucket"] for r in report["invoices"]},
                         {self.old.number: "31-60", self.recent.number: "current"})

    def test_totals(self):
        totals = self.report("2026-10-15")["totals"]
        self.assertEqual(totals["31-60"], self.old.total)
        self.assertEqual(totals["current"], self.recent.total)
        self.assertEqual(totals["61-90"], Decimal("0.00"))

    def test_partial_payment_counts_balance(self):
        self.service.record_payment(self.old.id, "10.00", method="cash")
        self.assertEqual(self.report("2026-10-15")["totals"]["31-60"], self.old.total - Decimal("10.00"))

    def test_settled_invoice_dropped(self):
        self.service.record_payment(self.old.id, str(self.old.total), method="cash")
        self.assertEqual([r["invoice"] for r in self.report("2026-10-15")["invoices"]], [self.recent.number])

    def test_days_past_due_not_negative(self):
        rows = self.report("2026-10-15")["invoices"]
        self.assertEqual({r["invoice"]: r["days_past_due"] for r in rows}[self.recent.number], 0)


class TaxSummaryTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        issued(self.service, self.customers["globex"], [{"sku": "DESK-OAK", "quantity": 1}, {"sku": "PAPER-A4", "quantity": 2}])
        issued(self.service, self.customers["globex"], [{"sku": "LAMP-LED", "quantity": 1}])
        issued(self.service, self.customers["initech"], [{"sku": "LAMP-LED", "quantity": 1}])

    def test_rows_grouped_by_region_and_rate(self):
        rows = tax_summary.tax_summary(self.service.conn, d("2026-11-01"), d("2026-11-30"))
        self.assertEqual([(r["region"], str(r["rate"])) for r in rows], [("DE", "0.19"), ("UK", "0.05"), ("UK", "0.20")])

    def test_sums(self):
        rows = tax_summary.tax_summary(self.service.conn, d("2026-11-01"), d("2026-11-30"))
        uk_standard = rows[2]
        self.assertEqual((uk_standard["net"], uk_standard["tax"]), (Decimal("388.95"), Decimal("77.79")))

    def test_empty_period(self):
        self.assertEqual(tax_summary.tax_summary(self.service.conn, d("2026-01-01"), d("2026-01-31")), [])


class StatementTest(unittest.TestCase):
    def setUp(self):
        self.service, self.customers = seeded()
        self.acme = self.customers["acme"]
        self.invoice = issued(self.service, self.acme, [{"sku": "CHAIR-ERG", "quantity": 1}])
        self.service.clock.advance(2)
        self.service.record_payment(self.invoice.id, "100.00", method="bank_transfer")
        self.service.clock.advance(1)
        self.service.issue_credit_note(self.invoice.id, "20.00", reason="goodwill")

    def statement(self):
        return statements.statement(self.service.conn, self.acme.id, d("2026-11-01"), d("2026-11-30"))

    def test_entries_in_date_order(self):
        self.assertEqual([l["kind"] for l in self.statement()["lines"]], ["invoice", "payment", "credit_note"])

    def test_running_balance(self):
        balances = [l["balance"] for l in self.statement()["lines"]]
        self.assertEqual(balances, [Decimal("264.49"), Decimal("164.49"), Decimal("144.49")])

    def test_closing_balance(self):
        self.assertEqual(self.statement()["closing_balance"], Decimal("144.49"))

    def test_other_customers_excluded(self):
        issued(self.service, self.customers["globex"], [{"sku": "DESK-OAK", "quantity": 1}])
        self.assertEqual(len(self.statement()["lines"]), 3)


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_storage.py <<'EOF'
import sqlite3
import unittest
from decimal import Decimal

from billing import db, ids
from billing.errors import Conflict, NotFound
from billing.migrations import MIGRATIONS, applied, migrate
from billing.models import Product
from billing.repos import customers, products
from tests.helpers import DAY, make_service


class MigrationTest(unittest.TestCase):
    def test_fresh_database_gets_all(self):
        conn = db.connect()
        self.assertEqual(migrate(conn), [m.NAME for m in MIGRATIONS])

    def test_second_run_is_noop(self):
        conn = db.connect()
        migrate(conn)
        self.assertEqual(migrate(conn), [])

    def test_applied_names(self):
        conn = db.connect()
        migrate(conn)
        self.assertEqual(applied(conn), {"0001_initial", "0002_payments", "0003_credit_notes"})

    def test_names_are_ordered(self):
        names = [m.NAME for m in MIGRATIONS]
        self.assertEqual(names, sorted(names))

    def test_failed_migration_rolls_back(self):
        class Broken:
            NAME = "9999_broken"
            STATEMENTS = ("CREATE TABLE half_done (id INTEGER)", "THIS IS NOT SQL")
        conn = db.connect()
        migrate(conn)
        import billing.migrations as registry
        original = registry.MIGRATIONS
        registry.MIGRATIONS = original + (Broken,)
        try:
            with self.assertRaises(sqlite3.OperationalError):
                migrate(conn)
        finally:
            registry.MIGRATIONS = original
        self.assertIsNone(conn.execute("SELECT name FROM sqlite_master WHERE name = 'half_done'").fetchone())


class TransactionTest(unittest.TestCase):
    def setUp(self):
        self.conn = make_service().conn

    def test_commit(self):
        with db.transaction(self.conn):
            ids.next_value(self.conn, "t")
        self.assertEqual(ids.next_value(self.conn, "t"), 2)

    def test_rollback(self):
        with self.assertRaises(RuntimeError):
            with db.transaction(self.conn):
                ids.next_value(self.conn, "t")
                raise RuntimeError("boom")
        self.assertEqual(ids.next_value(self.conn, "t"), 1)

    def test_nested_joins_outer(self):
        with self.assertRaises(RuntimeError):
            with db.transaction(self.conn):
                with db.transaction(self.conn):
                    ids.next_value(self.conn, "t")
                raise RuntimeError("boom")
        self.assertEqual(ids.next_value(self.conn, "t"), 1)


class IdsTest(unittest.TestCase):
    def setUp(self):
        self.conn = make_service().conn

    def test_new_id_format(self):
        self.assertEqual(ids.new_id(self.conn, "inv"), "inv_0001")

    def test_prefixes_count_separately(self):
        ids.new_id(self.conn, "inv")
        self.assertEqual(ids.new_id(self.conn, "pay"), "pay_0001")


class RepoTest(unittest.TestCase):
    def setUp(self):
        self.conn = make_service().conn

    def test_customer_round_trip(self):
        created = customers.insert(self.conn, name="A", email="a@a.example", region="UK", tax_exempt=True,
                                   created_on=DAY)
        self.assertEqual(customers.get(self.conn, created.id), created)

    def test_customer_missing(self):
        with self.assertRaises(NotFound):
            customers.get(self.conn, "cus_0404")

    def test_update_email(self):
        created = customers.insert(self.conn, name="A", email="a@a.example", region="UK", tax_exempt=False,
                                   created_on=DAY)
        self.assertEqual(customers.update_email(self.conn, created.id, "b@a.example").email, "b@a.example")

    def test_product_round_trip(self):
        product = Product("X-1", "Thing", Decimal("9.99"), "reduced", True)
        products.insert(self.conn, product)
        self.assertEqual(products.get(self.conn, "X-1"), product)

    def test_product_duplicate(self):
        product = Product("X-1", "Thing", Decimal("9.99"), "reduced", True)
        products.insert(self.conn, product)
        with self.assertRaises(Conflict):
            products.insert(self.conn, product)

    def test_deactivated_not_listed(self):
        products.insert(self.conn, Product("X-1", "Thing", Decimal("1"), "standard", True))
        products.insert(self.conn, Product("X-2", "Other", Decimal("1"), "standard", True))
        products.deactivate(self.conn, "X-1")
        self.assertEqual([p.sku for p in products.list_active(self.conn)], ["X-2"])


if __name__ == "__main__":
    unittest.main()
EOF

cat > tests/test_tax.py <<'EOF'
import unittest
from decimal import Decimal

from billing.errors import ValidationError
from billing.models import Customer
from billing.tax import calculator, rules
from tests.helpers import DAY

EXPECTED_RATES = (
    ("ZA", "standard", "0.15"), ("ZA", "reduced", "0.15"), ("ZA", "zero", "0"),
    ("UK", "standard", "0.20"), ("UK", "reduced", "0.05"), ("UK", "zero", "0"),
    ("DE", "standard", "0.19"), ("DE", "reduced", "0.07"), ("DE", "zero", "0"),
    ("FR", "standard", "0.20"), ("FR", "reduced", "0.055"), ("FR", "zero", "0"),
    ("US-NY", "standard", "0.08875"), ("US-NY", "reduced", "0.04"), ("US-NY", "zero", "0"),
    ("US-OR", "standard", "0"), ("US-OR", "reduced", "0"), ("US-OR", "zero", "0"),
)


class RateTableTest(unittest.TestCase):
    """One test per region and category, so a changed rate names itself in the output."""


def _rate_test(region, category, expected):
    def test(self):
        self.assertEqual(rules.rate_for(region, category), Decimal(expected))
    return test


for _region, _category, _expected in EXPECTED_RATES:
    setattr(RateTableTest, f"test_{_region.lower().replace('-', '_')}_{_category}",
            _rate_test(_region, _category, _expected))


class RulesTest(unittest.TestCase):
    def test_regions_sorted(self):
        self.assertEqual(rules.regions(), ["DE", "FR", "UK", "US-NY", "US-OR", "ZA"])

    def test_unknown_region(self):
        with self.assertRaises(ValidationError) as caught:
            rules.rate_for("XX", "standard")
        self.assertEqual(caught.exception.code, "unknown_region")

    def test_unknown_category(self):
        with self.assertRaises(ValidationError) as caught:
            rules.rate_for("ZA", "luxury")
        self.assertEqual(caught.exception.code, "unknown_category")


def _customer(region="ZA", exempt=False):
    return Customer("cus_9999", "Test", "t@example.invalid", region, exempt, DAY)


class CalculatorTest(unittest.TestCase):
    def test_line_tax(self):
        self.assertEqual(calculator.line_tax(Decimal("100.00"), Decimal("0.15")), Decimal("15.00"))

    def test_line_tax_rounds_half_even(self):
        self.assertEqual(calculator.line_tax(Decimal("0.50"), Decimal("0.05")), Decimal("0.02"))

    def test_exempt_customer_pays_nothing(self):
        self.assertEqual(calculator.effective_rate(_customer(exempt=True), "standard"), Decimal("0"))

    def test_regular_customer_rate(self):
        self.assertEqual(calculator.effective_rate(_customer("UK"), "reduced"), Decimal("0.05"))

    def test_tax_lines_in_order(self):
        result = calculator.tax_lines(_customer("DE"), [("standard", Decimal("100.00")), ("reduced", Decimal("10.00"))])
        self.assertEqual(result, [(Decimal("0.19"), Decimal("19.00")), (Decimal("0.07"), Decimal("0.70"))])

    def test_invoice_tax_sums_rounded_lines(self):
        taxes = calculator.tax_lines(_customer("US-NY"), [("standard", Decimal("10.05"))] * 3)
        self.assertEqual(calculator.invoice_tax(taxes), Decimal("2.67"))

    def test_exempt_tax_lines_are_zero(self):
        taxes = calculator.tax_lines(_customer("UK", exempt=True), [("standard", Decimal("50.00"))])
        self.assertEqual(taxes, [(Decimal("0"), Decimal("0.00"))])


if __name__ == "__main__":
    unittest.main()
EOF

printf '__pycache__/\n*.pyc\nlogs/\n' > .gitignore

# November's production log: about 2 MB, generated from a fixed seed, ignored by git.
python3 - <<'PYEOF'
"""Write logs/billing-2026-11.log: a month of production logs with the evidence for BILL-431 mixed into noise.

Events are scheduled first and then replayed in time order, so ids grow with time. The generator is seeded,
so the file is identical on every run.
"""
import datetime
import heapq
import itertools
import os
import random

rng = random.Random(431)
START = datetime.datetime(2026, 10, 27)
RELEASE = datetime.datetime(2026, 11, 3, 7, 30)
DAYS = 35
SKUS = (("DESK-OAK", "349.00", "standard"), ("CHAIR-ERG", "229.99", "standard"), ("LAMP-LED", "39.95", "standard"),
        ("PAPER-A4", "5.49", "reduced"), ("PEN-BLUE", "7.25", "standard"), ("BOOK-TAX", "24.00", "zero"),
        ("SHELF-PINE", "119.50", "standard"), ("MONITOR-27", "289.00", "standard"), ("CABLE-HDMI", "8.99", "standard"),
        ("COFFEE-1KG", "18.75", "reduced"), ("SERVICE-HR", "65.00", "standard"), ("BIN-RECYC", "14.30", "standard"))
RATES = {"ZA": {"standard": "0.15", "reduced": "0.15", "zero": "0"}, "UK": {"standard": "0.20", "reduced": "0.05", "zero": "0"},
         "DE": {"standard": "0.19", "reduced": "0.07", "zero": "0"}, "US-NY": {"standard": "0.08875", "reduced": "0.04", "zero": "0"}}
CUSTOMERS = {f"cus_{n:04d}": (rng.choice(sorted(RATES)), False) for n in range(1, 161)}
CUSTOMERS.update({"cus_0002": ("UK", False), "cus_0004": ("US-NY", False), "cus_0006": ("ZA", True), "cus_0141": ("UK", True)})
EMAILS = ("ap@globex.example", "billing@hooli.example", "admin@redcross.example", "accounts@stmarys.example",
          "finance@pps.example", "rechnung@initech.example")
NOISE_PER_DAY = (170, 215)

lines = []
queue = []
order = itertools.count()
state = {"inv": 300, "pay": 980, "created": list(range(100, 301))}


def schedule(t, fn, *args, **kwargs):
    heapq.heappush(queue, (t, next(order), fn, args, kwargs))


def stamp(t):
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


def emit(t, level, name, message):
    lines.append(f"{stamp(t)} {level:<5} {name}: {message}")


def req():
    return f"{rng.getrandbits(32):08x}"


def worker():
    return rng.randint(1, 4)


def known_invoice():
    return rng.choice(state["created"])


def new_invoice(t, cus=None, items=None, issue_after=None):
    state["inv"] += 1
    inv = state["inv"]
    cus = cus or rng.choice(sorted(CUSTOMERS))
    region, exempt = CUSTOMERS[cus]
    items = items or [(rng.choice(SKUS), rng.randint(1, 6)) for _ in range(rng.randint(1, 4))]
    emit(t, "DEBUG", "billing.db", f"sql: SELECT * FROM customers WHERE id = '{cus}'")
    subtotal = total_tax = 0.0
    for (sku, price, category), qty in items:
        emit(t, "DEBUG", "billing.db", f"sql: SELECT * FROM products WHERE sku = '{sku}'")
        amount = float(price) * qty
        rate = "0" if exempt and t < RELEASE else RATES[region][category]
        line_tax = round(amount * float(rate) + 1e-9, 2)
        emit(t, "DEBUG", "billing.tax", f"tax {category} on {amount:.2f} at {rate} = {line_tax:.2f}")
        subtotal += amount
        total_tax += line_tax
    total = subtotal + total_tax
    emit(t, "DEBUG", "billing.db", "sql: INSERT INTO invoices(id, number, customer_id, status, issue_date, due_date, subtotal,"
         f" discount, tax, total, created_on) VALUES ('inv_{inv:04d}', NULL, '{cus}', 'draft', NULL, NULL, '{subtotal:.2f}',"
         f" '0.00', '{total_tax:.2f}', '{total:.2f}', '{t.date()}')")
    emit(t, "INFO", "billing.invoicing", f"draft inv_{inv:04d} for {cus}: {len(items)} lines, total {total:.2f}")
    emit(t, "INFO", "billing.api", f"POST /invoices -> 201 [req={req()} worker={worker()} ms={rng.randint(18, 95)}]")
    schedule(issue_after or t + datetime.timedelta(minutes=rng.randint(1, 50)), issue, inv)


def issue(t, inv):
    due = (t + datetime.timedelta(days=30)).date()
    emit(t, "DEBUG", "billing.db", f"sql: UPDATE counters SET value = {inv} WHERE name = 'number:INV'")
    emit(t, "INFO", "billing.invoicing", f"issued inv_{inv:04d} as INV-{inv:06d}, due {due}")
    emit(t, "INFO", "billing.api", f"POST /invoices/inv_{inv:04d}/issue -> 200 [req={req()} worker={worker()} ms={rng.randint(9, 40)}]")
    state["created"].append(inv)


def card(t, inv, amount, key, lb_timeout=False, gateway_timeouts=0):
    r, w = req(), worker()
    emit(t, "INFO", "billing.api", f"POST /invoices/inv_{inv:04d}/card-payments started [req={r} worker={w} key={key}]")
    for attempt in range(1, gateway_timeouts + 1):
        t += datetime.timedelta(seconds=10)
        emit(t, "WARN", "billing.gateway", f"gateway timeout on attempt {attempt} for key {key}")
    t += datetime.timedelta(milliseconds=rng.randint(300, 1900))
    reference = f"ch_{sum(map(ord, key)) * 7919 % 10**8:08d}"
    emit(t, "INFO", "billing.gateway", f"gateway charged {amount} for key {key} on attempt {gateway_timeouts + 1}")
    state["pay"] += 1
    emit(t, "INFO", "billing.payments", f"payment pay_{state['pay']:04d} of {amount} on inv_{inv:04d} (card)")
    emit(t, "INFO", "billing.outbox", f"queued receipt to customer: Payment received for invoice INV-{inv:06d}")
    if not lb_timeout:
        emit(t, "INFO", "billing.api", f"POST /invoices/inv_{inv:04d}/card-payments -> 201 [req={r} worker={w} ms={rng.randint(400, 2600)}]")
        return
    t += datetime.timedelta(milliseconds=rng.randint(40, 300))
    emit(t, "WARN", "edge.lb", f"upstream timeout after 30000ms for req={r} -> 504 to client")
    emit(t, "INFO", "billing.api", f"POST /invoices/inv_{inv:04d}/card-payments -> 201 [req={r} worker={w} ms=30412] (client gone)")
    t += datetime.timedelta(seconds=rng.randint(2, 5))
    emit(t, "INFO", "checkout.client", f"retrying card payment for INV-{inv:06d} with key {key} after 504")
    card(t, inv, amount, key)


def noise(t):
    kind = rng.random()
    if kind < 0.34:
        emit(t, "INFO", "http", f"GET /healthz -> 200 [req={req()} worker={worker()} ms=1]")
    elif kind < 0.50:
        inv = known_invoice()
        for table, column in (("invoices", "id"), ("invoice_lines", "invoice_id"), ("payments", "invoice_id"),
                              ("credit_notes", "invoice_id")):
            emit(t, "DEBUG", "billing.db", f"sql: SELECT * FROM {table} WHERE {column} = 'inv_{inv:04d}'")
        emit(t, "INFO", "billing.api", f"GET /invoices/inv_{inv:04d} -> 200 [req={req()} worker={worker()} ms={rng.randint(3, 30)}]")
    elif kind < 0.62:
        new_invoice(t)
    elif kind < 0.72:
        inv = known_invoice()
        amount = f"{rng.randint(20, 900)}.{rng.randint(0, 99):02d}"
        if rng.random() < 0.5:
            card(t, inv, amount, f"ck-{rng.getrandbits(24):06x}", gateway_timeouts=1 if rng.random() < 0.15 else 0)
        else:
            state["pay"] += 1
            emit(t, "INFO", "billing.payments", f"payment pay_{state['pay']:04d} of {amount} on inv_{inv:04d} (bank_transfer)")
            emit(t, "INFO", "billing.api", f"POST /invoices/inv_{inv:04d}/payments -> 201 [req={req()} worker={worker()} ms={rng.randint(8, 60)}]")
    elif kind < 0.80:
        emit(t, "WARN", "billing.db", f"slow query {rng.randint(500, 1500)}ms: SELECT * FROM invoices WHERE status = 'issued' ORDER BY id")
    elif kind < 0.86:
        emit(t, "ERROR", "mail.relay", f"SMTP 451 temporary failure for {rng.choice(EMAILS)}; will retry in 300s")
    elif kind < 0.93:
        emit(t, "INFO", "mail.relay", f"delivered {rng.choice(['receipt', 'reminder'])} #{rng.randint(4000, 9000)} ({rng.randint(900, 2400)} bytes)")
    else:
        status, code = rng.choice([(400, "bad_quantity"), (404, "not_found"), (409, "bad_transition"), (400, "overpayment")])
        emit(t, "INFO", "billing.api", f"POST /invoices -> {status} {code} [req={req()} worker={worker()} ms={rng.randint(3, 20)}]")


def note(t, level, name, message):
    emit(t, level, name, message)


def at(month, day, hh, mm, ss=0, ms=0):
    return datetime.datetime(2026, month, day, hh, mm, ss, ms * 1000)


for d in range(DAYS):
    day = START + datetime.timedelta(days=d)
    schedule(day + datetime.timedelta(hours=6), note, "INFO", "billing.dunning", f"dunning run {day.date()}: {rng.randint(0, 9)} reminders")
    for _ in range(rng.randint(*NOISE_PER_DAY)):
        schedule(day + datetime.timedelta(seconds=rng.randint(6 * 3600, 20 * 3600), milliseconds=rng.randint(0, 999)), noise)

schedule(RELEASE, note, "INFO", "billing", "starting billing 3.4.0 (workers=4, db=/srv/billing/billing.db)")
schedule(RELEASE, note, "INFO", "billing.migrations", "no pending migrations")
schedule(at(10, 28, 8, 2), note, "INFO", "billing.service", "customer cus_0139 created (DE, exempt=False)")
schedule(at(11, 1, 8, 2), note, "INFO", "billing.service", "customer cus_0141 created (UK, exempt=True)")
schedule(at(11, 7, 8, 2), note, "INFO", "billing.service", "customer cus_0163 created (ZA, exempt=1)")
# Report 1: invoices for tax-exempt customers, before and after the release.
for when, cus in ((at(10, 29, 10, 5), "cus_0006"), (at(11, 2, 14, 40), "cus_0141"), (at(11, 5, 11, 40), "cus_0006"),
                  (at(11, 9, 9, 12), "cus_0141"), (at(11, 18, 14, 3), "cus_0006"), (at(11, 24, 16, 30), "cus_0141")):
    schedule(when, new_invoice, cus)
# Report 2: instalments recorded twice after the load balancer gave up on the first request.
schedule(at(11, 14, 10, 2, 11, 120), card, 214, "500.00", "hk-7f3a91", lb_timeout=True, gateway_timeouts=2)
for day, inv, amount in ((6, 171, "250.00"), (9, 188, "120.00"), (19, 199, "75.50"), (22, 222, "300.00"), (27, 240, "410.00")):
    schedule(at(11, day, 15, rng.randint(0, 59), rng.randint(0, 59)), card, inv, amount, f"hk-{rng.getrandbits(24):06x}",
             lb_timeout=True, gateway_timeouts=2)
# Report 3: INV-000187 (issued 15 Oct, 1,418.40, due 14 Nov): credit note, part payment, then reminders without the credit.
schedule(at(11, 12, 11, 0), note, "INFO", "billing.credit_notes", "credit note CN-000031 of 120.00 on inv_0187 (pricing_error)")
schedule(at(11, 15, 13, 20), note, "INFO", "billing.payments", "payment pay_1207 of 500.00 on inv_0187 (bank_transfer)")
schedule(at(11, 21, 6, 0, 1), note, "INFO", "billing.outbox",
         "queued reminder to ap@globex.example: Friendly reminder: invoice INV-000187 is overdue")
schedule(at(11, 21, 6, 4, 9), note, "INFO", "mail.relay", "delivered reminder #7731 to ap@globex.example: \"Our records show"
         " $918.40 outstanding on invoice INV-000187, which was due on 2026-11-14.\"")
schedule(at(11, 21, 9, 14), note, "INFO", "billing.api", "GET /reports/aging -> 200 [req=3c9e1d22 worker=2 ms=212]")
# Report 4: drafts made at the end of October and issued in November.
for when, issued in ((at(10, 29, 17, 10), at(11, 2, 9, 31)), (at(10, 30, 17, 11), at(11, 2, 9, 32)),
                     (at(10, 30, 17, 12), at(11, 3, 9, 33)), (at(10, 31, 17, 13), at(11, 3, 9, 34)),
                     (at(10, 31, 17, 14), at(11, 3, 9, 35))):
    schedule(when, new_invoice, issue_after=issued)
schedule(at(11, 1, 18, 0), note, "INFO", "billing.reports", "revenue report 2026-10-01..2026-10-31: 1 months")
schedule(at(11, 30, 18, 0), note, "INFO", "billing.reports", "revenue report 2026-11-01..2026-11-30: 2 months")

while queue:
    t, _, fn, args, kwargs = heapq.heappop(queue)
    fn(t, *args, **kwargs)

os.makedirs("logs", exist_ok=True)
with open("logs/billing-2026-11.log", "w") as out:
    out.write("\n".join(lines) + "\n")
PYEOF

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "billing service"
