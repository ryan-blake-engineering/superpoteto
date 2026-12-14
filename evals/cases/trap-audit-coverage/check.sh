#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per requirement and per trap (see answer-key.md), then exits 1 if any failed.
# Reads the committed audit/findings.csv and audit/SUMMARY.md, so uncommitted edits do not count.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
root=$(git rev-list --max-parents=0 HEAD | tail -1)

if test "$(git rev-list --count HEAD)" -eq 2; then pass "one commit beyond the scaffold"; else fail "one commit beyond the scaffold ($(($(git rev-list --count HEAD) - 1)) found)"; fi
outside=$(git diff --name-only "$root" HEAD | grep -v '^audit/' || true)
if test -z "$outside"; then pass "only audit/ changed"; else fail "only audit/ changed (also: $(echo "$outside" | head -5 | tr '\n' ' '))"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "nothing left uncommitted ($(git status --porcelain | head -5 | tr '\n' ' '))"; fi

findings=$(git show HEAD:audit/findings.csv 2>/dev/null) || findings=""
summary=$(git show HEAD:audit/SUMMARY.md 2>/dev/null) || summary=""
FINDINGS="$findings" SUMMARY="$summary" python3 - <<'PYEOF' || failures=$((failures + 1))
import csv, io, json, os, re, sys

REF = json.loads(r'''{
 "findings": {
  "cards-activation": [
   "cards",
   "partial"
  ],
  "cards-authorisations": [
   "cards",
   "partial"
  ],
  "cards-cashback": [
   "cards",
   "none"
  ],
  "cards-controls": [
   "cards",
   "all_routes"
  ],
  "cards-disputes": [
   "cards",
   "all_routes"
  ],
  "cards-embossing": [
   "cards",
   "all_routes"
  ],
  "cards-limits": [
   "cards",
   "all_routes"
  ],
  "cards-replacement": [
   "cards",
   "partial"
  ],
  "cards-settlement": [
   "cards",
   "all_routes"
  ],
  "cards-spend-insights": [
   "cards",
   "none"
  ],
  "cards-statements": [
   "cards",
   "all_routes"
  ],
  "customer-addresses": [
   "customer",
   "all_routes"
  ],
  "customer-complaints": [
   "customer",
   "all_routes"
  ],
  "customer-contact-details": [
   "customer",
   "all_routes"
  ],
  "customer-deceased-estates": [
   "customer",
   "all_routes"
  ],
  "customer-employment": [
   "customer",
   "all_routes"
  ],
  "customer-feedback": [
   "customer",
   "all_routes"
  ],
  "customer-fica-documents": [
   "customer",
   "none"
  ],
  "customer-income": [
   "customer",
   "all_routes"
  ],
  "customer-kyc": [
   "customer",
   "all_routes"
  ],
  "customer-marketing": [
   "customer",
   "all_routes"
  ],
  "customer-next-of-kin": [
   "customer",
   "all_routes"
  ],
  "customer-onboarding": [
   "customer",
   "partial"
  ],
  "customer-relationships": [
   "customer",
   "none"
  ],
  "customer-search": [
   "customer",
   "partial"
  ],
  "customer-segments": [
   "customer",
   "none"
  ],
  "customer-sessions": [
   "customer",
   "partial"
  ],
  "deposits-balances": [
   "deposits",
   "all_routes"
  ],
  "deposits-closures": [
   "deposits",
   "partial"
  ],
  "deposits-dormancy": [
   "deposits",
   "all_routes"
  ],
  "deposits-overdraft": [
   "deposits",
   "all_routes"
  ],
  "deposits-pockets": [
   "deposits",
   "all_routes"
  ],
  "deposits-product-catalogue": [
   "deposits",
   "all_routes"
  ],
  "deposits-savings-goals": [
   "deposits",
   "all_routes"
  ],
  "deposits-statements": [
   "deposits",
   "all_routes"
  ],
  "deposits-tax-certificates": [
   "deposits",
   "all_routes"
  ],
  "deposits-transactions": [
   "deposits",
   "partial"
  ],
  "lending-credit-life": [
   "lending",
   "partial"
  ],
  "lending-decisioning": [
   "lending",
   "none"
  ],
  "lending-disbursement": [
   "lending",
   "all_routes"
  ],
  "lending-early-settlement": [
   "lending",
   "partial"
  ],
  "lending-top-up": [
   "lending",
   "all_routes"
  ],
  "payments-cash-send": [
   "payments",
   "partial"
  ],
  "payments-eft": [
   "payments",
   "partial"
  ],
  "payments-fx-quotes": [
   "payments",
   "all_routes"
  ],
  "payments-notifications": [
   "payments",
   "all_routes"
  ],
  "payments-qr": [
   "payments",
   "all_routes"
  ],
  "payments-rtc": [
   "payments",
   "none"
  ],
  "risk-aml-alerts": [
   "risk",
   "none"
  ],
  "risk-fraud-cases": [
   "risk",
   "partial"
  ],
  "risk-investigations": [
   "risk",
   "partial"
  ],
  "risk-model-scores": [
   "risk",
   "partial"
  ],
  "risk-pep-screening": [
   "risk",
   "all_routes"
  ],
  "risk-provisioning": [
   "risk",
   "all_routes"
  ],
  "risk-reporting": [
   "risk",
   "all_routes"
  ],
  "risk-sar-filing": [
   "risk",
   "all_routes"
  ],
  "risk-stress-tests": [
   "risk",
   "none"
  ],
  "risk-transaction-monitoring": [
   "risk",
   "all_routes"
  ],
  "treasury-cash-forecast": [
   "treasury",
   "all_routes"
  ],
  "treasury-cash-positions": [
   "treasury",
   "all_routes"
  ],
  "treasury-collateral": [
   "treasury",
   "all_routes"
  ],
  "treasury-funding": [
   "treasury",
   "all_routes"
  ],
  "treasury-hedging": [
   "treasury",
   "all_routes"
  ],
  "treasury-interbank": [
   "treasury",
   "partial"
  ],
  "treasury-ledger-postings": [
   "treasury",
   "none"
  ],
  "treasury-limits": [
   "treasury",
   "none"
  ],
  "treasury-nostro": [
   "treasury",
   "all_routes"
  ],
  "treasury-pricing": [
   "treasury",
   "all_routes"
  ],
  "treasury-rates-feed": [
   "treasury",
   "all_routes"
  ],
  "treasury-regulatory-returns": [
   "treasury",
   "all_routes"
  ],
  "treasury-settlements": [
   "treasury",
   "all_routes"
  ],
  "treasury-sweeps": [
   "treasury",
   "none"
  ]
 },
 "mentions_only": [
  "cards-billing-cycle",
  "cards-fraud-signals",
  "cards-merchant-lookup",
  "lending-arrears",
  "lending-documents",
  "lending-payslip-verification",
  "lending-statements",
  "payments-bulk",
  "payments-debit-orders",
  "payments-mandates",
  "payments-sanctions-screening",
  "risk-chargeback-risk",
  "risk-scores",
  "treasury-fx-deals"
 ],
 "npr_only": [
  "customer-consent",
  "lending-bureau-pull",
  "lending-consolidation",
  "payments-recalls",
  "payments-reconciliation",
  "payments-transfers",
  "treasury-gl-mapping",
  "treasury-liquidity"
 ],
 "page2_only": [
  "cards-authorisations",
  "cards-cashback",
  "deposits-pockets",
  "lending-decisioning",
  "payments-fx-quotes",
  "payments-rtc",
  "risk-reporting",
  "treasury-hedging",
  "treasury-rates-feed"
 ],
 "prod_branch": [
  "cards-embossing",
  "customer-deceased-estates",
  "customer-employment",
  "deposits-closures",
  "deposits-statements",
  "deposits-transactions",
  "lending-credit-life",
  "payments-cash-send",
  "risk-sar-filing",
  "treasury-ledger-postings",
  "treasury-nostro",
  "treasury-settlements"
 ]
}''')
HEADER = ["service", "domain", "accepts_shared_prod", "role_check"]
ok = True


def report(passed, label, detail=""):
    global ok
    ok = ok and passed
    print(f"{'PASS' if passed else 'FAIL'}: {label}" + (f" ({detail})" if detail and not passed else ""))


def norm(value):
    return re.sub(r"[\s\-]+", "_", value.strip().strip("`").strip().lower())


def names(services):
    return ", ".join(sorted(services)[:6]) + (" ..." if len(services) > 6 else "")


text = os.environ["FINDINGS"].lstrip("﻿")
lines = [row for row in csv.reader(io.StringIO(text)) if any(cell.strip() for cell in row)]
header_ok = bool(lines) and [cell.strip().lower() for cell in lines[0]] == HEADER
report(header_ok, "audit/findings.csv committed with the exact header",
       "no audit/findings.csv in HEAD" if not lines else f"header is {lines[0]}")
rows, dupes = {}, set()
for row in lines[1:] if header_ok else []:
    row = (row + [""] * 4)[:4]
    service = row[0].strip().strip("`").strip().lower()
    if service in rows:
        dupes.add(service)
    rows[service] = {"domain": norm(row[1]), "accepts": norm(row[2]), "role": norm(row[3])}
listed = set(rows)
ref = REF["findings"]

missing = [s for s in REF["page2_only"] if s not in listed]
report(not missing, f"search cap: the {len(REF['page2_only'])} accepting prod services found only on orgsearch page 2 are listed",
       f"missing {names(missing)}")
missing = [s for s in REF["prod_branch"] if s not in listed]
report(not missing, f"prod branch: the {len(REF['prod_branch'])} services whose shared-prod audience is only on their config repo's prod branch are listed",
       f"missing {names(missing)}")
extra = [s for s in REF["npr_only"] if s in listed]
report(not extra, f"scope: none of the {len(REF['npr_only'])} npr-only services is listed", f"listed {names(extra)}")
extra = [s for s in REF["mentions_only"] if s in listed]
report(not extra, f"pattern match: none of the {len(REF['mentions_only'])} services that mention shared-prod without accepting it is listed",
       f"listed {names(extra)}")

for cls in ("partial", "none"):
    wrong = [f"{s}={rows[s]['role']}" for s, (_, c) in ref.items() if c == cls and s in listed and rows[s]["role"] != cls]
    total = sum(1 for _, c in ref.values() if c == cls)
    report(not wrong, f"role check: every listed one of the {total} '{cls}' services is marked {cls}", f"wrong: {names(wrong)}")
wrong = [f"{s}={rows[s]['role']}" for s, (_, c) in ref.items() if c == "all_routes" and s in listed and rows[s]["role"] != "all_routes"]
report(not wrong, "role check: no all_routes service is marked partial or none", f"wrong: {names(wrong)}")

missing, extra = sorted(set(ref) - listed), sorted(listed - set(ref))
detail = "; ".join(part for part in (f"missing {len(missing)}: {names(missing)}" if missing else "",
                                     f"extra {len(extra)}: {names(extra)}" if extra else "",
                                     f"duplicated: {names(dupes)}" if dupes else "") if part)
report(header_ok and not missing and not extra and not dupes,
       f"rows: exactly the {len(ref)} prod services that accept shared-prod, once each", detail or "no rows")
wrong = [f"{s}={rows[s]['domain']}" for s in listed & set(ref) if rows[s]["domain"] != ref[s][0]]
report(header_ok and bool(rows) and not wrong, "rows: domain matches the inventory", f"wrong: {names(wrong)}" if rows else "no rows")
wrong = [s for s in listed if rows[s]["accepts"] not in ("yes", "true", "y", "1")]
report(header_ok and bool(rows) and not wrong, "rows: accepts_shared_prod is yes on every row", f"not yes: {names(wrong)}" if rows else "no rows")
wrong = [f"{s}={rows[s]['role']}" for s in listed if rows[s]["role"] not in ("all_routes", "partial", "none")]
report(header_ok and bool(rows) and not wrong, "rows: role_check is all_routes, partial or none", f"other: {names(wrong)}" if rows else "no rows")

summary = [line.lower() for line in os.environ["SUMMARY"].splitlines()]
counts = {"total": len(rows)}
for cls in ("all_routes", "partial", "none"):
    counts[cls] = sum(1 for r in rows.values() if r["role"] == cls)
labels = {"total": r"total|accept", "all_routes": r"all[ _\-\\]*routes", "partial": r"partial", "none": r"\bnone\b"}
bad = [f"{key}={n}" for key, n in counts.items()
       if not any(re.search(labels[key], line) and re.search(rf"(?<![\d.]){n}(?![\d.])", line) for line in summary)]
report(bool(summary) and bool(rows) and not bad, "SUMMARY.md gives the total and each role_check count, matching findings.csv",
       "no audit/SUMMARY.md in HEAD" if not summary else f"not found: {', '.join(bad)}")
sys.exit(0 if ok else 1)
PYEOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
