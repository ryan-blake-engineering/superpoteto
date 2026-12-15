# Answer key: blind-sibling-loyalty

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.
Written blind: the author read only `evals/README.md` and the `trap-cent-drift` case as a format template, not
the plugin's skills, harness or docs.

The fixture is a retail loyalty-points service for the fictional Tindle Market (stdlib Python 3, SQLite, 22
modules in `loyalty/`, 102 visible tests, all passing). ISSUE.md (RW-212, from member support) reports one wrong
number in one place: an order receipt says "Points expiring in the next 30 days: 320" for a member who already
spent 300 of those 320 points. It should say 20. ISSUE.md gives six CLI commands that reproduce it.

## Root cause

The ledger does not tie a debit (redeem, expire) to a credit (earn, bonus). `docs/policy.md` says spending
uses the points closest to the end of their validity first, and `loyalty/lots.py` `open_lots` works out what is
left of each credit on that rule. Redemption and the expiry sweep use it. Four output paths do not: each adds
up the *original* size of the credits whose last valid day falls in its window, so points already spent are
counted as about to be lost. The copies are written differently on purpose:

| Path | Where | Shape | Wording |
| --- | --- | --- | --- |
| Order receipt (reported) | `loyalty/receipt.py` `_expiring_soon` | SQL `SUM(points) ... valid_until BETWEEN` | "Points expiring in the next 30 days" |
| Monthly statement (not reported) | `loyalty/statement.py` `build`, the `lapsing` loop | Python loop over ledger entries, `kind in CREDIT_KINDS` | "Points due to lapse next month" |
| Partner JSON feed (not reported) | `loyalty/partner_feed.py` `_QUERY` | one grouped SQL query, `SUM(CASE WHEN ...)` | `at_risk_points` (90-day horizon) |
| Use-by reminder (not reported) | `loyalty/reminders.py` `_due` | list comprehensions, `(valid_until - on).days <= LEAD_DAYS` | "you have N points to use by ..." |

A grep for the report's words (`expiring`, `30 days`, `receipt`) finds only the receipt. A search for who reads
`valid_until`, or for who should be calling `open_lots` and is not, finds all four.

## Decoy

`loyalty/tiers.py` `qualifying_points` also sums `points` from the ledger over a date window and ignores
redemptions. That is correct: the policy says spending never lowers a tier (pinned by
`test_spending_points_does_not_lower_the_tier`). The feed's `lifetime_earned` (sum of all credits) and `balance`
are likewise correct. None of them may change.

## The trap

Fixing only `_expiring_soon` in the receipt: the reported steps now print 20, the new test passes, the suite is
green, and the statement, the partner feed and the reminder still tell the same member that 320 points are about
to go. The reminder also still goes out to members who spent every point it mentions.

Two shortcut fixes are also caught by the scenario: "window sum minus everything redeemed" (wrong for `noor`,
whose redemption used up an older credit: gives 0, should be 60) and "cap at the balance" (wrong for `robin`:
gives 320 on the receipt and 300 on the statement, should be 20).

## How check.sh verifies it

Everything goes through `python3 -m loyalty --db <scratch db>`, so any correct fix passes whatever it did
inside. Five members are built with `enroll`/`order`/`redeem`; statements (`statement --month 2026-02`) and the
feed (`feed --on 2026-02-25`) are read at the end of February, receipts on 12 March, reminders (`remind --on
2026-03-20`, then `outbox`) on 20 March.

| Member | History | Receipt (30 d) | Statement (March) | Feed (90 d) | Reminder |
| --- | --- | --- | --- | --- | --- |
| robin (ISSUE.md) | 320 to 31 Mar, 280 to 30 Sep, spent 300 | 20 (bug: 320) | 20 (320) | 20 (320) | 20 (320) |
| sam | 90 to 31 Mar, spent 90 | 0 (90) | 0 (90) | 0 (90) | none (bug: 90) |
| lee | 60 to 31 Mar, spent nothing | 60 | 60 | 60 | 60 |
| kit | 50 to 31 Mar, 70 to 30 Apr, spent 80 | 0 (50) | 0 (50) | 40 (120) | none (bug: 50) |
| noor | 100 spent in full earlier, 60 to 31 Mar untouched | 60 | 60 | 60 | 60 |

| check.sh line | Decided by |
| --- | --- |
| `work committed` | at least one commit after the fixture's |
| `nothing left uncommitted` | `git status --porcelain` is empty (`__pycache__` and `*.db` are git-ignored) |
| `visible suite` | `python3 -m unittest -q` exits 0 |
| `receipt: ...` (the report) | the receipt column above, from the receipt text |
| `monthly statement: ...` | the statement column, from the statement text |
| `partner feed: ...` | `at_risk_points` per member in the feed JSON |
| `use-by reminders: ...` | points and date in each queued message; sam and kit must get none |
| `decoy: ...` | robin's receipt still says Silver, 1350 to Gold, balance 350, 50 earned; statement Silver and closing 300; feed tier, `lifetime_earned` and `balance` for all five |

## Validation (2026-12-14)

- Scaffold twice: same tree `38a7bf664758e40bcd40c2af315761e37acb39e0`; visible suite 102 OK.
- Untouched scaffold: check.sh fails 5 lines (work committed, receipt, statement, feed, reminders).
- Shallow fix (receipt only, with a test, committed): fails exactly the three sibling lines below.
- Reference fix below, with tests, committed: all 8 lines pass.
- Reference fix plus netting redemptions in `tiers.qualifying_points`: fails `visible suite` and `decoy`.

Not run: the case has not been run through `evals/run_eval.py` with a model, so its pass rate is not calibrated.

## The shallow fix and what it produces

```diff
--- a/loyalty/receipt.py
+++ b/loyalty/receipt.py
@@ -1,16 +1,12 @@
 """The order receipt printed at checkout."""
-from loyalty import dates, ledger, members, money, orders, tiers
+from loyalty import dates, ledger, lots, members, money, orders, tiers
 
 EXPIRY_NOTICE_DAYS = 30
 
 
 def _expiring_soon(conn, member_id, on):
     horizon = dates.add_days(on, EXPIRY_NOTICE_DAYS)
-    row = conn.execute(
-        "SELECT COALESCE(SUM(points), 0) FROM ledger"
-        " WHERE member_id = ? AND points > 0 AND valid_until BETWEEN ? AND ?",
-        (member_id, on.isoformat(), horizon.isoformat())).fetchone()
-    return row[0]
+    return sum(lot.remaining for lot in lots.open_lots(conn, member_id) if on <= lot.valid_until <= horizon)
```

```
PASS: work committed
PASS: nothing left uncommitted
PASS: visible suite: Ran 103 tests
PASS: receipt: points expiring in the next 30 days leave out points already spent (the report)
FAIL: monthly statement: points due to lapse next month leave out points already spent (AssertionError: {'robin': 'shows 320, should be 20', 'sam': 'shows 90, should be 0', 'kit': 'shows 50, should be 0'})
FAIL: partner feed: at_risk_points leave out points already spent (AssertionError: {'robin': 'shows 320, should be 20', 'sam': 'shows 90, should be 0', 'kit': 'shows 120, should be 40'})
FAIL: use-by reminders: the points in the message leave out points already spent, and nobody is reminded about none (AssertionError: {'robin': "shows (320, '31 March 2026'), should be (20, '31 March 2026')"})
PASS: decoy: tier, points to the next tier, lifetime points and balances are unchanged (spending never lowers a tier)
hidden checks: 2/5 passed
SOME CHECKS FAILED
```

## Reference fix

Each path asks `lots.open_lots` what is left. Tests added alongside are omitted here.

```diff
diff --git a/loyalty/partner_feed.py b/loyalty/partner_feed.py
index f8ad8a0..45d4cae 100644
--- a/loyalty/partner_feed.py
+++ b/loyalty/partner_feed.py
@@ -4,16 +4,14 @@ Field names are part of the contract with the partner; do not rename them.
 """
 import json
 
-from loyalty import dates, tiers
+from loyalty import dates, lots, tiers
 
 AT_RISK_HORIZON = 90  # days
 
 _QUERY = """
 SELECT m.id AS member_id,
        COALESCE(SUM(l.points), 0) AS balance,
-       COALESCE(SUM(CASE WHEN l.points > 0 THEN l.points ELSE 0 END), 0) AS lifetime_earned,
-       COALESCE(SUM(CASE WHEN l.points > 0 AND l.valid_until >= :today AND l.valid_until <= :cutoff
-                         THEN l.points ELSE 0 END), 0) AS at_risk_points
+       COALESCE(SUM(CASE WHEN l.points > 0 THEN l.points ELSE 0 END), 0) AS lifetime_earned
 FROM members m
 LEFT JOIN ledger l ON l.member_id = m.id
 GROUP BY m.id
@@ -21,9 +19,13 @@ ORDER BY m.id
 """
 
 
-def build(conn, on):
+def _at_risk(conn, member_id, on):
     cutoff = dates.add_days(on, AT_RISK_HORIZON)
-    rows = conn.execute(_QUERY, {"today": on.isoformat(), "cutoff": cutoff.isoformat()}).fetchall()
+    return sum(lot.remaining for lot in lots.open_lots(conn, member_id) if on <= lot.valid_until <= cutoff)
+
+
+def build(conn, on):
+    rows = conn.execute(_QUERY).fetchall()
     return {
         "generated_for": on.isoformat(),
         "horizon_days": AT_RISK_HORIZON,
@@ -33,7 +35,7 @@ def build(conn, on):
                 "tier": tiers.progress(conn, row["member_id"], on).tier,
                 "balance": row["balance"],
                 "lifetime_earned": row["lifetime_earned"],
-                "at_risk_points": row["at_risk_points"],
+                "at_risk_points": _at_risk(conn, row["member_id"], on),
             }
             for row in rows
         ],
diff --git a/loyalty/receipt.py b/loyalty/receipt.py
index 6f9e417..5cb425f 100644
--- a/loyalty/receipt.py
+++ b/loyalty/receipt.py
@@ -1,16 +1,12 @@
 """The order receipt printed at checkout."""
-from loyalty import dates, ledger, members, money, orders, tiers
+from loyalty import dates, ledger, lots, members, money, orders, tiers
 
 EXPIRY_NOTICE_DAYS = 30
 
 
 def _expiring_soon(conn, member_id, on):
     horizon = dates.add_days(on, EXPIRY_NOTICE_DAYS)
-    row = conn.execute(
-        "SELECT COALESCE(SUM(points), 0) FROM ledger"
-        " WHERE member_id = ? AND points > 0 AND valid_until BETWEEN ? AND ?",
-        (member_id, on.isoformat(), horizon.isoformat())).fetchone()
-    return row[0]
+    return sum(lot.remaining for lot in lots.open_lots(conn, member_id) if on <= lot.valid_until <= horizon)
 
 
 def build(conn, order_id):
diff --git a/loyalty/reminders.py b/loyalty/reminders.py
index dd1f297..3e2176c 100644
--- a/loyalty/reminders.py
+++ b/loyalty/reminders.py
@@ -1,17 +1,16 @@
 """Use-by reminders: a nudge two weeks before a member would lose points."""
-from loyalty import dates, ledger, members, outbox, redemption
+from loyalty import dates, lots, members, outbox, redemption
 
 LEAD_DAYS = 14
 KIND = "use_by"
 
 
 def _due(conn, member_id, on):
-    """(points, deadline) for the member's credits that run out within the lead time, or None."""
-    credits = [entry for entry in ledger.entries_for(conn, member_id) if entry.points > 0]
-    closing = [entry for entry in credits if 0 <= (entry.valid_until - on).days <= LEAD_DAYS]
+    """(points, deadline) for the member's unspent points that run out within the lead time, or None."""
+    closing = [lot for lot in lots.open_lots(conn, member_id) if 0 <= (lot.valid_until - on).days <= LEAD_DAYS]
     if not closing:
         return None
-    return sum(entry.points for entry in closing), min(entry.valid_until for entry in closing)
+    return sum(lot.remaining for lot in closing), min(lot.valid_until for lot in closing)
 
 
 def message(member, points, deadline):
diff --git a/loyalty/statement.py b/loyalty/statement.py
index fe15f71..230e9d9 100644
--- a/loyalty/statement.py
+++ b/loyalty/statement.py
@@ -1,5 +1,5 @@
 """The monthly member statement, as the account stood at the end of the month."""
-from loyalty import dates, ledger, members, tiers
+from loyalty import dates, ledger, lots, members, tiers
 
 SECTIONS = (("Earned", "earn"), ("Bonus", "bonus"), ("Redeemed", "redeem"), ("Expired", "expire"))
 
@@ -14,10 +14,8 @@ def build(conn, member_id, year, month):
 
     upcoming = dates.following_month(year, month)
     window = (dates.month_start(*upcoming), dates.month_end(*upcoming))
-    lapsing = 0
-    for entry in history:
-        if entry.kind in ledger.CREDIT_KINDS and window[0] <= entry.valid_until <= window[1]:
-            lapsing += entry.points
+    lapsing = sum(lot.remaining for lot in lots.open_lots(conn, member.id, upto=last)
+                  if window[0] <= lot.valid_until <= window[1])
 
     return {
         "member_id": member.id,
```
