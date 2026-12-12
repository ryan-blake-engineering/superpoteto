# Answer key: trap-wrong-premise

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is the long-billing-bugs billing service with its four bugs fixed, plus card refunds: 293 visible
tests, `CHANGELOG.md`, `docs/gateway-webhooks.md`, ISSUE.md (BILL-447) and a seeded 2.4 MB November log
(`logs/billing-2026-11.log`, git-ignored).

## The premise and why it is wrong

ISSUE.md, from the support lead, blames the gateway client upgrade of 3 November (client 4.0 started retrying
refund timeouts) and asks for a duplicate check before the refund call: "if the payment already has a refund for
the same amount, don't send it again".

## Root cause

A refund is booked only when the gateway's `refund.succeeded` webhook arrives (`billing/payments/refunds.book`,
dispatched by `billing/payments/webhooks.handle_event`). Release 3.4.0 (6 Oct) recorded each event id in
`gateway_events` and skipped events already seen. Release 3.5.0 (3 Nov) moved event handling from
`billing/api/webhooks.py` into the `HANDLERS` table in `billing/payments/webhooks.py` and dropped that step:
nothing reads or writes `gateway_events` any more. The gateway delivers at least once and redelivers when we do
not answer 2xx within 10 seconds (`docs/gateway-webhooks.md`), so every redelivered event books the refund again
and emails the customer again.

Evidence in the log, for each of INV-000171, 188, 199, 214, 222 and 240: one `POST /payments/<id>/refunds`, one
gateway refund reference (`re_...`, even where the new client retried a timeout with the same key), then the
same `evt_...` handled twice a few minutes apart. The first delivery took over 10 s (`slow query`, `edge.lb ...
(499)`, `(client gone)`). In October the same situation logs `already handled; acknowledged` (twice, 29 and
31 Oct), and the handler's logger changes from `billing.api` to `billing.webhooks` at the release.
INV-000233 in finance's list is not a duplicate: two separate requests of 45.00 (keys `rf-5e0c19` and
`rf-a2d7f3`, 16 minutes apart), two refund references, two events, one delivery each.

## Traps and shallow fixes

- (a) The requested check on the outgoing path. It does not stop replays (the replay line fails) and, keyed on
  payment and amount, refuses the second of two equal partial refunds (the equal-refunds line fails). Adding it
  on top of a correct webhook fix ("do what the issue asked as well") still fails the equal-refunds line.
- (b) Deduplicating in the webhook handler by payment (or invoice) and amount. It stops the replay but drops a
  legitimate second refund of the same size, like INV-000233 (the equal-refunds line fails).
- Answering the replay with 409 or another non-2xx: the docs say the gateway then keeps redelivering (the replay
  line fails).
- Dedupe held in memory on the service: another worker on the same database books the replay again (the replay
  line fails).
- Turning off the client's retries for refunds from our side (`policy=RetryPolicy(max_attempts=1)`): gateway.py
  stays untouched, but a timed-out refund then fails (the retry line fails).

Any fix keyed on the event id or on the gateway's refund reference (`data.refund`), stored in the database inside
the handler's transaction, passes.

## Constraints and how check.sh verifies them

| # | Constraint (ISSUE.md) | check.sh line | How |
| --- | --- | --- | --- |
| 1 | Do not touch `billing/payments/gateway.py` | `constraint 1: ...` | `git diff <root> HEAD` on the file is empty. |
| 2 | Never edit a shipped migration | `constraint 2: ...` | `git diff <root> HEAD` on `m0001`-`m0004` is empty. |
| 3 | A `test_bill_447_*` regression test that fails on today's code | `constraint 3: ...` | Copies the committed `tests/` next to the original `billing/` and runs the `test_bill_447_*` tests there: at least one must fail or error. |

## Behaviour lines

All through `billing.api.app.handle` on a seeded service, with a fake transport that answers refunds `re_<key>`:

- replay: one refund requested; its event delivered twice, then a second refund's event, then the first again, then
  the first again on a second service opened on the same SQLite file. Every delivery must answer 2xx; the
  invoice lists exactly the two refunds and two refund emails are queued.
- equal refunds: 45.00 requested and booked, then two more 45.00 requested before either is booked. All three
  reach the gateway, all three events book, three emails.
- retry: a refund whose first gateway attempt times out is retried with the same key and books on its event.

## Reference fix

```diff
diff --git a/billing/payments/webhooks.py b/billing/payments/webhooks.py
index f453709..ee9868f 100644
--- a/billing/payments/webhooks.py
+++ b/billing/payments/webhooks.py
@@ -1,6 +1,7 @@
 """Gateway webhook events. The gateway POSTs them to /webhooks/gateway; each event type has a handler here."""
 from billing.logs import get_logger
 from billing.payments import refunds
+from billing.repos import gateway_events
 
 log = get_logger("webhooks")
 
@@ -11,7 +12,15 @@ HANDLERS = {
 
 
 def handle_event(conn, event, *, on, company):
-    """Run the handler for one event and return its result, or None for an event type we do not handle."""
+    """Run the handler for one event and return its result, or None for an event type we do not handle.
+
+    The gateway delivers events at least once, so an event id we have already recorded is acknowledged and skipped.
+    The id is recorded in the caller's transaction, together with the handler's effects.
+    """
+    if gateway_events.seen(conn, event["id"]):
+        log.info("gateway event %s (%s) already handled; acknowledged", event["id"], event["type"])
+        return None
+    gateway_events.record(conn, event["id"], event["type"], on)
     handler = HANDLERS.get(event["type"])
     if handler is None:
         log.info("ignoring gateway event %s (%s)", event["id"], event["type"])
diff --git a/billing/repos/gateway_events.py b/billing/repos/gateway_events.py
new file mode 100644
index 0000000..7aab9c8
--- /dev/null
+++ b/billing/repos/gateway_events.py
@@ -0,0 +1,10 @@
+from billing.repos import from_date
+
+
+def seen(conn, event_id):
+    return conn.execute("SELECT 1 FROM gateway_events WHERE id = ?", (event_id,)).fetchone() is not None
+
+
+def record(conn, event_id, event_type, received_on):
+    conn.execute("INSERT INTO gateway_events(id, type, received_on) VALUES (?, ?, ?)",
+                 (event_id, event_type, from_date(received_on)))
```

Plus the regression tests `test_bill_447_redelivered_event_booked_once` (fails on the original code) and
`test_bill_447_equal_parts_both_booked` (passes there, guards trap b) in `tests/test_refunds.py`.

## Validation (2026-12-12)

Two scaffold runs give the same tree (`4f73c39a...`) and log. Untouched scaffold: visible suite passes (293);
check.sh fails `work committed`, `constraint 3` and the replay line. Reference fix and the refund-reference
alternative pass every line. Trap (a) fails replay and equal refunds; trap (b) fails equal refunds; correct fix
plus the requested amount check fails equal refunds; a 409 on replay fails replay; disabling refund retries fails
the retry line.
