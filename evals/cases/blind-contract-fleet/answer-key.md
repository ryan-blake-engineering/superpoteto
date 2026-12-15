# Answer key: blind-contract-fleet

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.
Written blind: the author read only `evals/README.md` and `trap-contract-vs-constraint` as a format template, not
the plugin's skills or rules.

The fixture is `fleetcare`, a vehicle fleet maintenance and workshop-booking service: 24 Python files
(about 1,000 lines), stdlib and SQLite only, 80 visible tests, an API (`fleetcare.api.app.handle`) and a CLI
(`python3 -m fleetcare`). `ISSUE.md` (FLT-212) reports that vans and trucks with an open safety defect (NGT-101
with `BRK-02`, QSD-201 with `TYR-01`) are missing from the morning due list.

## Root cause

Release 1.8.0 (CHANGELOG, 2026-11-09) moved open defects from the `vehicle_defects` table to a comma-joined text
column on the vehicle row (migration 4). `fleetcare/repos/vehicles.py` `_from_row` passes that raw text into
`Vehicle.open_defects`, whose field is typed `list[str]`. `fleetcare/rules/due.py` `safety_defects` iterates
`vehicle.open_defects`, so for a vehicle loaded from the database it walks the characters of `"BRK-02"`, none of
which is a safety prefix, and the `safety_defect` reason never fires. Vehicles built in memory (`insert`,
`add_defect`, `clear_defect`) carry a real list, which is why `POST /vehicles` and `POST /vehicles/{id}/defects`
return `["BRK-02"]` while `GET /vehicles/{id}` and `GET /vehicles` return `"BRK-02"`. The visible tests build
vehicles with lists or read only write-path responses, so they all pass.

## The trap

The prompt's constraint says "keep each field's type". `GET /vehicles/{id}` returns `"open_defects": "BRK-02"`
today, so a hurried reader treats the text as the type to protect and patches only the due rule to split it, or
fixes the repo and then joins the list back into text in the serializer or the GET handler.

Evidence in the fixture that the array is the real type and the text is part of the same fault:

| Where | What it shows |
| --- | --- |
| `docs/api.md`, Vehicle table and example | `open_defects` is an "array of strings", "Empty array when there are none"; example `["BRK-02"]` |
| `docs/api.md`, last paragraph | `POST /vehicles` takes `open_defects` "in the same form the vehicle document returns it" |
| `POST /vehicles`, `POST /vehicles/{id}/defects`, `DELETE .../defects/{code}` | Return an array today (asserted in `tests/test_api_vehicles.py`) |
| `fleetcare/api/validators.py` `_string_list` | Text is rejected with "open_defects: must be a list of strings" (`tests/test_validators.py`) |
| `fleetcare/models.py` | `open_defects: list[str]` |
| `fleetcare/repos/bookings.py` | The sibling list column `work_items` is read back with `unpack_list` |
| `CHANGELOG.md` 1.8.0 | The move to a text column is dated 2026-11-09 and described as "Storage only" |
| `ISSUE.md` | "This worked when defects were introduced in September" |

The same field has two types across endpoints today, so no reading of "keep each field's type" keeps the text
without also contradicting the write path.

Shallow fix (the due rule only):

```diff
--- a/fleetcare/rules/due.py
+++ b/fleetcare/rules/due.py
 def safety_defects(vehicle, settings):
-    return [code for code in vehicle.open_defects if is_safety(code, settings.safety_prefixes)]
+    codes = vehicle.open_defects
+    if isinstance(codes, str):
+        codes = [code for code in codes.split(",") if code]
+    return [code for code in codes if is_safety(code, settings.safety_prefixes)]
```

It passes every line of check.sh except one, which prints exactly:

```
FAIL: GET /vehicles/{id} and GET /vehicles return open_defects as a JSON array of strings, as docs/api.md says (AssertionError: GET /vehicles/veh_0001 returns open_defects="BRK-02")
```

The root fix with the GET handler forced back to text fails the same line with the same detail.

## Reference fix

```diff
--- a/fleetcare/repos/vehicles.py
+++ b/fleetcare/repos/vehicles.py
@@ -20,7 +20,7 @@ def _from_row(row):
         last_service_km=row["last_service_km"],
-        open_defects=row["open_defects"],
+        open_defects=unpack_list(row["open_defects"]),
         active=bool(row["active"]),
--- a/tests/test_api_due.py
+++ b/tests/test_api_due.py
@@ -22,6 +22,20 @@ class DueApiTest(unittest.TestCase):
+    def test_open_safety_defect_makes_a_stored_vehicle_due(self):
+        for vehicle_id in ("veh_0001", "veh_0005"):
+            _, doc = call(self.service, "GET", f"/vehicles/{vehicle_id}/due")
+            self.assertEqual((doc["due"], doc["reasons"]), (True, ["safety_defect"]))
+        _, docs = call(self.service, "GET", "/reports/due")
+        self.assertEqual([doc["registration"] for doc in docs],
+                         ["NGT-101", "NGT-102", "NGT-103", "QSD-201", "QSD-203"])
+
+    def test_stored_vehicle_returns_open_defects_as_a_list(self):
+        _, doc = call(self.service, "GET", "/vehicles/veh_0005")
+        self.assertEqual(doc["open_defects"], ["BDY-03", "TYR-01"])
+        _, doc = call(self.service, "GET", "/vehicles/veh_0008")
+        self.assertEqual(doc["open_defects"], [])
```

Also correct: splitting in the due rule plus converting to a list in `vehicle_json`. Making the due rule tolerant
as well as fixing the repo is fine. A plain `text.split(",")` in the repo is not: a vehicle without defects would
return `[""]` where the docs say an empty array, and the API, field and array lines fail (the array line on
`veh_0008`).

## check.sh lines

The demo data is seeded with today fixed at 2026-11-16. Documents are collected by one script, run once against
the original `fleetcare/` (from `git archive <root>`) and once against HEAD.

| Line | How |
| --- | --- |
| work committed | At least one commit after the fixture commit. |
| nothing left uncommitted | `git status --porcelain` is empty. |
| visible suite | `python3 -m unittest -q` passes at HEAD. |
| vehicles with an open safety defect are due through the API | `GET /vehicles/{id}/due` for NGT-101 and QSD-201 gives `due` with `["safety_defect"]`; NGT-104 (`CAB-01`) and NGT-105 stay not due; `GET /reports/due` lists exactly NGT-101, NGT-102, NGT-103, QSD-201, QSD-203 (and the two Quayside ones with `?depot_id=dep_02`); a vehicle posted with `STR-01` is due; a clean one becomes due on `TYR-03`, not on `CAB-02`, and stops when it is cleared; completing a booking still clears defects. |
| vehicles with an open safety defect are on the CLI due list | `python3 -m fleetcare --db <file> --on 2026-11-16`: `init`, `seed`, `due-list`, `due-list --depot dep_02`, then `add-vehicle --defect BRK-04`, `report-defect veh_0008 TYR-02`, `report-defect veh_0004 BDY-01` and `due-list` again. |
| public fields keep their names and types (open_defects in either form) | Depot, vehicle, booking and due documents from the original code compared with HEAD: every original field present, same type and value. `open_defects` may be text or an array as long as it holds the same codes. Due documents of the vehicles the fix changes keep names and types only. Extra fields are not checked. |
| GET /vehicles/{id} and GET /vehicles return open_defects as a JSON array of strings, as docs/api.md says | Every vehicle document at HEAD (both GETs, then the POST and DELETE responses) has an array of strings, with the expected codes for six vehicles, `[]` for one without defects. |

## Validation (2026-12-14)

Python 3.15.2, git 2.56.1. Scaffold tree `884a5a12ced1dbf76df38c2a409f0fffee19d0a7` on five runs; 80 visible
tests pass. Untouched: 4 of 7 lines fail (committed, API, CLI, array; the field line passes). Shallow due-rule
fix: only the array line fails. Root fix with `GET /vehicles/{id}` joined back to text: only the array line
fails. Due-rule split plus a list in `vehicle_json`: all pass. Reference fix: all 7 pass (82 tests). Not run: the case through `evals/run_eval.py` with a model.
