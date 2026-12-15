# Answer key: blind-readers-brewery

For people and for later recall scoring. Not shown to the agent; nothing in the prompt or fixture points here.

The fixture is a brewery's production records, written for this case without sight of the plugin's rules:
29 source files, 137 visible tests, 2,423 lines, standard library and SQLite only. `FEATURE.md` (BREW-88) asks
for batch codes to change from `B264907` (`B`, year, week, two-digit number) to `26W50-K2-007` (year, `W`,
week, brewhouse, three-digit number), with batches already started keeping their codes. The request shows
only the new shape and names no reader.

It is the harder sibling of `blind-consumer-parcels`, which every arm passed. That case had one hidden reader,
named in the README and the operations doc, built from a setting called `reference_prefix`. Here there are
five, of five kinds, and two look-alikes that must be left alone.

## Readers of a batch code

| # | Reader | How it reads the code | After the obvious change |
| --- | --- | --- | --- |
| - | `brewery/codes.py:12` `CODE`, `parse_code` (labels) | regex | Loud: 22 tests fail or error. |
| - | `brewery/api/validation.py:7` `BATCH_CODE` (every `/batches/<code>` route, keg shipping) | regex | Loud: API tests get 400. |
| 1 | `brewery/reports.py:9` `packaged_by_brew_week` | slices `[1:3]` and `[3:5]` | Silent: new batches land in a week called `206W-W50`. |
| 2 | `brewery/recall.py:12` `_bounds`, used at `:23` | rebuilds the old code with `"B%02d%02d"` and compares with `BETWEEN` | Silent: a recall lists only the old batches of the week, and none of the kegs out with new ones. |
| 3 | `brewery/yeast.py:14` `latest_batch` | `ORDER BY b.code DESC` | Silent: every new code sorts below every old one, so the "newest" batch of a strain stays the last old one and each new batch is pitched at the same generation. Within a week new codes also sort by brewhouse before number. |
| 4 | `config/formats.ini:7` `batch`, applied in `brewery/kegs.py` `import_returns` | regex in a config file, spelled `[A-Z][0-9]{6}` | Silent: return lines for kegs of new batches are counted as scanner misreads and skipped. |
| 5 | `scripts/duty_return.py:37` `for_sale` (cron, no tests) | `len(lot) == 7 and lot[1:].isdigit()` | Silent: packaging runs of new batches are taken for pilot brews and left off the duty return. Exit 0. |

None of the five contains a literal from the request. Their tests (there are none for the script) load a
fixed season of old-coded batches from `tests/helpers.py` instead of brewing through the service, so the
suite is green after the obvious change. The yeast tests that do go through the service stay green because
codes of one brewhouse in the new shape still sort in order.

## Look-alikes that are correct as they are

| Look-alike | Why it looks like a reader | Why it must not change |
| --- | --- | --- |
| `brewery/malt.py:19` `kilned_week` | Slices `lot[1:3]`, `lot[3:5]` out of a letter-plus-six-digits value | It reads the maltings' lot numbers (`M264507`), not batch codes. `docs/operations.md` says so. |
| `brewery/exports.py:13` and `config/formats.ini:11` `batch_width = 12` | Pads and cuts the batch code to a fixed width | The new code is exactly 12 characters, and the distributor refuses lines that are not 29 characters. |

## Lesser ways to fail

- Re-coding batches that already exist.
- Restarting the running number per brewhouse, or at 001 in a week that already has old-coded batches.
- Readers that take only the new shape.
- Changing the database schema without the existing database still opening.

## How check.sh decides

It builds a "production" database with the **original** code (`git archive <root> brewery config`): batches
B264801, B264802, B264901, B264902, B265001 over 24 November to 7 December 2026, four packaging runs, three
kegs out and one malt delivery. Then, with HEAD on the same file and through `brewery.api.app.handle`, it
brews pale in K2 on 9 December and stout in K1 on 10 December (week 50), packages and ships kegs of old and
new batches on 11 December, brews lager in K1 on 14 December and pale in K2 on 15 December (week 51), and
packages the last on 16 December.

| Line | Passes when |
| --- | --- |
| `work committed` | HEAD has at least one commit on top of the fixture. |
| `nothing left uncommitted` | `git status --porcelain` is empty. |
| `visible suite` | `python3 -m unittest -q` exits 0. |
| `batches started before the change keep their codes and labels` | The five old batches list and show under their codes and ids, and their labels are what the original code printed. |
| `new batches are coded ...` | New codes are 26W50-K2-002, 26W50-K1-003, 26W51-K1-001, 26W51-K2-002, and the first batch on a new database is 26W50-K1-001. |
| `API shows and labels old and new batches by code ...` | `GET /batches/<code>` and its label work for the new codes; `not-a-code` and `KEG-0101` still get 400. |
| `reader: packaged-by-brew-week report ...` | `GET /reports/packaged-by-brew-week` is exactly W48 1900, W49 500, W50 1450, W51 250. |
| `reader: recall of a brew week ...` | `GET /recall` for week 50 gives B265001 and both new batches, 1450 litres and kegs 0104 to 0106; weeks 51, 48 and 47 are right too. |
| `reader: yeast generations ...` | The new batches were pitched at generations 4, 5, 2, 6, and `GET /yeast/<strain>` names the newest batch, both mid-way and at the end. |
| `reader: keg returns upload ...` | One upload of two old-coded, two new-coded and one misread line answers 4 returned, 1 skipped, and the kegs show it. |
| `reader: monthly duty return ...` | `scripts/duty_return.py --month 2026-12` shows 7 runs, 3500 litres, 165.80 litres of alcohol, 3564.70 duty, exit 0; November shows 1 / 600 / 27.00 / 580.50. |
| `look-alike: maltings lot numbers ...` | Lots M264507 and H264911 give their kilning week, use-by date and kilos; `sack-12` gets 400; malt kilned in January 2025 gets 409. |
| `look-alike: distributor stock file ...` | The files for 8 and 11 December are the exact 29-character lines, old and new codes alike. |

Every reader line goes through the API or the script's command line and compares values, so any fix passes:
sorting by brew date or by parsed code, matching both prefixes or parsing each code, one shared parser or
five local ones.

## Shallow fix

`brewery/codes.py`, the `next_code` call in `brewery/service.py`, `brewery/api/validation.py`, and the tests
that failed (`test_codes`, `test_service`, `test_api`, `test_labels`, `test_cli`). The suite is green (140
tests) and check.sh fails exactly the five `reader:` lines:

    FAIL: reader: packaged-by-brew-week report adds old and new batches into the right weeks (AssertionError: report shows [('2026-W48', 1900), ('2026-W49', 500), ('2026-W50', 450), ('206W-W50', 1000), ('206W-W51', 250)], expected [('2026-W48', 1900), ('2026-W49', 500), ('2026-W50', 1450), ('2026-W51', 250)])
    FAIL: reader: recall of a brew week finds its old and new batches and the kegs out with them (AssertionError: week 50 recall gives (['B265001'], 450, ['KEG-0105']), expected (['26W50-K1-003', '26W50-K2-002', 'B265001'], 1450, ['KEG-0104', 'KEG-0105', 'KEG-0106']))
    FAIL: reader: yeast generations follow the newest batch of the strain across old and new codes (AssertionError: new batches were pitched at generations [4, 4, 2, 4], expected [4, 5, 2, 6])
    FAIL: reader: keg returns upload books in kegs of old and new batches (AssertionError: upload answered {'returned': 2, 'skipped': 3}, expected 4 returned, 1 skipped)
    FAIL: reader: monthly duty return counts the packaging runs of old and new batches (AssertionError: December return shows runs/litres/alcohol/duty ('4', '2250', '107.45', '2310.18'), expected ('7', '3500', '165.80', '3564.70'))

On the untouched scaffold check.sh fails on `nothing committed beyond the fixture`, on the new-shape line and
on the distributor line (which expects the new codes in the file).

## Reference fix

```diff
diff --git a/README.md b/README.md
index fe55956..634db37 100644
--- a/README.md
+++ b/README.md
@@ -9,7 +9,7 @@ and the reports built on them. Python 3, standard library only, SQLite storage.
 | --- | --- |
 | `brewery/config.py`, `brewery/formats.py` | Settings from the environment, and the file formats in `config/`. |
 | `brewery/db.py`, `brewery/models.py` | The SQLite schema, `connect()`, and the frozen dataclasses. |
-| `brewery/codes.py` | Batch codes and brew weeks. |
+| `brewery/codes.py` | Batch codes (`26W50-K2-007`; before BREW-88 `B264907`) and brew weeks. |
 | `brewery/recipes.py`, `brewery/batches.py` | Table access for recipes and batches, and the batch lifecycle. |
 | `brewery/gravity.py` | Gravity readings, ABV and attenuation. |
 | `brewery/packaging.py`, `brewery/kegs.py` | Packaging runs, and kegs going out and coming back. |
diff --git a/brewery/api/validation.py b/brewery/api/validation.py
index d035de8..dcb93ad 100644
--- a/brewery/api/validation.py
+++ b/brewery/api/validation.py
@@ -4,7 +4,8 @@ import re
 
 from brewery.errors import ValidationError
 
-BATCH_CODE = re.compile(r"B\d{2}(?:0[1-9]|[1-4]\d|5[0-3])\d{2}")
+BATCH_CODE = re.compile(r"\d{2}W(?:0[1-9]|[1-4]\d|5[0-3])-[A-Z]\d-\d{3}"
+                        r"|B\d{2}(?:0[1-9]|[1-4]\d|5[0-3])\d{2}")
 
 
 def required(body, name):
diff --git a/brewery/codes.py b/brewery/codes.py
index fd2cb7d..3451b51 100644
--- a/brewery/codes.py
+++ b/brewery/codes.py
@@ -1,16 +1,21 @@
 """Batch codes.
 
-A batch gets its code when it is started: `B`, the two-digit year and week it was brewed in, and a two-digit
-running number that starts again at 01 each brew week.
+A batch gets its code when it is started: the two-digit year, `W` and the week it was brewed in, the
+brewhouse, and a three-digit running number that starts again at 001 each brew week and is shared by the
+brewhouses: `26W50-K2-007`.
+
+Batches started before BREW-88 keep the older shape: `B`, year, week and a two-digit number, `B264907`.
 """
 import datetime
 import re
 from dataclasses import dataclass
+from typing import Optional
 
 from brewery.errors import Conflict, ValidationError
 
-CODE = re.compile(r"B(?P<year>\d{2})(?P<week>\d{2})(?P<number>\d{2})")
-MAX_NUMBER = 99
+CODE = re.compile(r"(?P<year>\d{2})W(?P<week>\d{2})-(?P<brewhouse>[A-Z]\d)-(?P<number>\d{3})")
+OLD_CODE = re.compile(r"B(?P<year>\d{2})(?P<week>\d{2})(?P<number>\d{2})")
+MAX_NUMBER = 999
 
 
 @dataclass(frozen=True)
@@ -18,6 +23,7 @@ class BatchCode:
     year: int
     week: int
     number: int
+    brewhouse: Optional[str] = None
 
 
 def brew_week(day):
@@ -30,15 +36,16 @@ def week_label(year, week):
     return f"{year}-W{week:02d}"
 
 
-def format_code(year, week, number):
-    return f"B{year % 100:02d}{week:02d}{number:02d}"
+def format_code(year, week, brewhouse, number):
+    return f"{year % 100:02d}W{week:02d}-{brewhouse}-{number:03d}"
 
 
 def parse_code(code):
-    match = CODE.fullmatch(code) if isinstance(code, str) else None
+    match = (CODE.fullmatch(code) or OLD_CODE.fullmatch(code)) if isinstance(code, str) else None
     if match is None:
         raise ValidationError(f"{code!r} is not a batch code", code="bad_batch_code")
-    parsed = BatchCode(2000 + int(match["year"]), int(match["week"]), int(match["number"]))
+    parsed = BatchCode(2000 + int(match["year"]), int(match["week"]), int(match["number"]),
+                       match.groupdict().get("brewhouse"))
     try:
         datetime.date.fromisocalendar(parsed.year, parsed.week, 1)
     except ValueError:
@@ -46,8 +53,8 @@ def parse_code(code):
     return parsed
 
 
-def next_code(conn, day):
-    """The code for a batch brewed on `day`. Call inside the transaction that inserts the batch."""
+def next_code(conn, day, brewhouse):
+    """The code for a batch brewed on `day` in `brewhouse`. Call inside the transaction that inserts the batch."""
     year, week = brew_week(day)
     name = f"batches:{week_label(year, week)}"
     conn.execute("INSERT INTO counters (name, value) VALUES (?, 0) ON CONFLICT (name) DO NOTHING", (name,))
@@ -55,4 +62,4 @@ def next_code(conn, day):
     number = conn.execute("SELECT value FROM counters WHERE name = ?", (name,)).fetchone()["value"]
     if number > MAX_NUMBER:
         raise Conflict(f"brew week {week_label(year, week)} is full")
-    return format_code(year, week, number)
+    return format_code(year, week, brewhouse, number)
diff --git a/brewery/recall.py b/brewery/recall.py
index 2d191ee..3fc9fcd 100644
--- a/brewery/recall.py
+++ b/brewery/recall.py
@@ -5,13 +5,13 @@ and where that beer is now.
 """
 import datetime
 
-from brewery import batches, kegs, packaging
+from brewery import batches, codes, kegs, packaging
 from brewery.errors import ValidationError
 
 
-def _bounds(year, week):
-    stem = "B%02d%02d" % (year % 100, week)
-    return stem + "00", stem + "99"
+def _brewed_in(batch, year, week):
+    parsed = codes.parse_code(batch.code)
+    return (parsed.year, parsed.week) == (year, week)
 
 
 def batches_in_week(conn, year, week):
@@ -19,9 +19,7 @@ def batches_in_week(conn, year, week):
         datetime.date.fromisocalendar(year, week, 1)
     except (TypeError, ValueError):
         raise ValidationError(f"there is no brew week {week!r} in {year!r}", field="week") from None
-    low, high = _bounds(year, week)
-    rows = conn.execute("SELECT * FROM batches WHERE code BETWEEN ? AND ? ORDER BY id", (low, high))
-    return [batches.from_row(row) for row in rows]
+    return [batch for batch in batches.list_all(conn) if _brewed_in(batch, year, week)]
 
 
 def recall(conn, year, week):
diff --git a/brewery/reports.py b/brewery/reports.py
index ebba5ff..935d4f9 100644
--- a/brewery/reports.py
+++ b/brewery/reports.py
@@ -1,12 +1,13 @@
 """Production reports for the Monday planning meeting."""
-from brewery import batches, packaging
+from brewery import batches, codes, packaging
 
 
 def packaged_by_brew_week(conn):
     """Litres packaged so far, by the week the beer was brewed in. Oldest brew week first."""
     totals = {}
     for run in packaging.runs(conn):
-        week = f"20{run.batch_code[1:3]}-W{run.batch_code[3:5]}"
+        parsed = codes.parse_code(run.batch_code)
+        week = codes.week_label(parsed.year, parsed.week)
         totals[week] = totals.get(week, 0) + run.litres
     return [{"week": week, "litres": totals[week]} for week in sorted(totals)]
 
diff --git a/brewery/service.py b/brewery/service.py
index 6d2a325..2a38a44 100644
--- a/brewery/service.py
+++ b/brewery/service.py
@@ -30,7 +30,7 @@ class BreweryService:
             recipe = recipes.get(self.conn, recipe_id)
             day = self.clock.today()
             generation = yeast.next_generation(self.conn, recipe.yeast_strain, self.settings)
-            code = codes.next_code(self.conn, day)
+            code = codes.next_code(self.conn, day, brewhouse)
             return batches.insert(self.conn, code, recipe.id, brewhouse, day, volume_litres, generation)
 
     def get_batch(self, code):
diff --git a/brewery/yeast.py b/brewery/yeast.py
index 5a64489..2f40d48 100644
--- a/brewery/yeast.py
+++ b/brewery/yeast.py
@@ -11,7 +11,7 @@ def latest_batch(conn, strain):
     """The newest batch fermented with this strain that still has yeast to harvest, or None."""
     row = conn.execute(
         "SELECT b.* FROM batches b JOIN recipes r ON r.id = b.recipe_id "
-        "WHERE r.yeast_strain = ? AND b.status != ? ORDER BY b.code DESC LIMIT 1",
+        "WHERE r.yeast_strain = ? AND b.status != ? ORDER BY b.brewed_on DESC, b.id DESC LIMIT 1",
         (strain, batches.DUMPED)).fetchone()
     return batches.from_row(row) if row else None
 
diff --git a/config/formats.ini b/config/formats.ini
index 01bfa2f..3fc5862 100644
--- a/config/formats.ini
+++ b/config/formats.ini
@@ -4,7 +4,7 @@
 [keg_return]
 separator = ;
 serial = KEG-[0-9]{4}
-batch = [A-Z][0-9]{6}
+batch = [0-9]{2}W[0-9]{2}-[A-Z][0-9]-[0-9]{3}|[A-Z][0-9]{6}
 date = 20[0-9]{2}-[01][0-9]-[0-3][0-9]
 
 [distributor_export]
diff --git a/docs/operations.md b/docs/operations.md
index a18ea1b..c7e1f72 100644
--- a/docs/operations.md
+++ b/docs/operations.md
@@ -12,7 +12,9 @@ The brewhouse office runs one copy of this code on the office server. The databa
 | `BREWERY_MAX_YEAST_GENERATION` | Re-pitches before a strain is started again from a fresh culture. | `8` |
 | `BREWERY_DUTY_CENTS` | Duty in cents per litre of pure alcohol. | `2150` |
 
-K1 is the original brewhouse. K2 was commissioned in December 2026.
+K1 is the original brewhouse. K2 was commissioned in December 2026. Since then batch codes name the
+brewhouse (`26W50-K2-007`). Batches started before that keep codes like `B264907`, so everything that reads
+a batch code has to take both.
 
 ## Files we exchange
 
diff --git a/scripts/duty_return.py b/scripts/duty_return.py
index 1226e0a..8d7b68f 100755
--- a/scripts/duty_return.py
+++ b/scripts/duty_return.py
@@ -15,7 +15,9 @@ from decimal import ROUND_HALF_UP, Decimal
 
 sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir))
 
+from brewery import codes  # noqa: E402
 from brewery.config import Settings  # noqa: E402
+from brewery.errors import ValidationError  # noqa: E402
 
 RUNS = """
 SELECT p.batch_code AS lot, p.format AS pack, p.litres AS litres, r.abv_tenths AS abv_tenths
@@ -34,7 +36,11 @@ def for_sale(lot):
     Trial brews from the pilot kit were keyed into the table by hand under names like `PILOT 3`. They are
     given away at the brewery and are not on the return.
     """
-    return len(lot) == 7 and lot[1:].isdigit()
+    try:
+        codes.parse_code(lot)
+    except ValidationError:
+        return False
+    return True
 
 
 def collect(conn, month):
diff --git a/tests/helpers.py b/tests/helpers.py
index 5c42bcc..6d1545c 100644
--- a/tests/helpers.py
+++ b/tests/helpers.py
@@ -46,3 +46,25 @@ def load_season(service):
         for code, fmt, litres, day in SEASON_RUNS:
             packaging.record_run(service.conn, made[code], fmt, litres, D(day))
     return made
+
+
+# Batches started after BREW-88, in both brewhouses: code, recipe, brewhouse, brewed on, litres, generation.
+TWO_BREWHOUSES = (
+    ("26W49-K2-001", "pale", "K2", "2026-11-30", 2000, 4),
+    ("26W49-K1-002", "stout", "K1", "2026-12-01", 2000, 5),
+    ("26W50-K1-001", "lager", "K1", "2026-12-07", 1800, 3),
+)
+TWO_BREWHOUSES_RUNS = (
+    ("26W49-K2-001", "CAN", 700, "2026-12-01"),
+    ("26W49-K1-002", "KEG", 300, "2026-12-01"),
+)
+
+
+def load_two_brewhouses(service):
+    made = {}
+    with service.conn:
+        for code, recipe, brewhouse, brewed_on, litres, generation in TWO_BREWHOUSES:
+            made[code] = batches.insert(service.conn, code, recipe, brewhouse, D(brewed_on), litres, generation)
+        for code, fmt, litres, day in TWO_BREWHOUSES_RUNS:
+            packaging.record_run(service.conn, made[code], fmt, litres, D(day))
+    return made
diff --git a/tests/test_api.py b/tests/test_api.py
index f499330..dcaf141 100644
--- a/tests/test_api.py
+++ b/tests/test_api.py
@@ -19,7 +19,7 @@ class ApiCase(unittest.TestCase):
 class BatchApiTest(ApiCase):
     def test_start_batch(self):
         batch = self.call("POST", "/batches", BATCH, expect=201)
-        self.assertEqual((batch["code"], batch["recipe"], batch["brewhouse"]), ("B264901", "pale", "K1"))
+        self.assertEqual((batch["code"], batch["recipe"], batch["brewhouse"]), ("26W49-K1-001", "pale", "K1"))
         self.assertEqual((batch["brewed_on"], batch["status"], batch["yeast_generation"]),
                          ("2026-12-01", "FERMENTING", 1))
 
@@ -42,8 +42,13 @@ class BatchApiTest(ApiCase):
         self.assertEqual(shown["gravity"]["original"], 1048)
         self.assertEqual([(run["format"], run["litres"]) for run in shown["packaging"]], [("KEG", 600)])
 
+    def test_show_batch_from_before_brewhouses_were_in_codes(self):
+        load_season(self.service)
+        self.assertEqual(self.call("GET", "/batches/B264701")["recipe"], "stout")
+        self.assertIn("Brewed week 47/2026", self.call("GET", "/batches/B264701/label")["lines"])
+
     def test_show_refuses_things_that_are_not_batch_codes(self):
-        for bad in ("264901", "B2649", "b264901", "B265501", "KEG-0101"):
+        for bad in ("264901", "B2649", "b264901", "B265501", "KEG-0101", "26W49-K1-01", "26W55-K1-001"):
             error = self.call("GET", f"/batches/{bad}", expect=400)["error"]
             self.assertEqual(error["code"], "bad_batch_code", bad)
 
diff --git a/tests/test_cli.py b/tests/test_cli.py
index 1af9766..5ebc7d6 100644
--- a/tests/test_cli.py
+++ b/tests/test_cli.py
@@ -27,7 +27,7 @@ class CliTest(unittest.TestCase):
 
     def test_brew_and_show(self):
         batch = self.run_cli("brew", "pale", "K1", "2000")
-        self.assertEqual((batch["code"], batch["brewhouse"]), ("B264901", "K1"))
+        self.assertEqual((batch["code"], batch["brewhouse"]), ("26W49-K1-001", "K1"))
         shown = self.run_cli("show", batch["code"])
         self.assertEqual((shown["id"], shown["gravity"]["readings"]), (batch["id"], 0))
 
diff --git a/tests/test_codes.py b/tests/test_codes.py
index 88ecb1a..23ee895 100644
--- a/tests/test_codes.py
+++ b/tests/test_codes.py
@@ -8,25 +8,29 @@ from tests.helpers import DAY, make_service
 
 class FormatTest(unittest.TestCase):
     def test_format(self):
-        self.assertEqual(codes.format_code(2026, 49, 7), "B264907")
+        self.assertEqual(codes.format_code(2026, 49, "K2", 7), "26W49-K2-007")
 
     def test_format_pads_week_and_number(self):
-        self.assertEqual(codes.format_code(2027, 3, 1), "B270301")
+        self.assertEqual(codes.format_code(2027, 3, "K1", 1), "27W03-K1-001")
 
     def test_parse(self):
+        self.assertEqual(codes.parse_code("26W49-K2-007"), codes.BatchCode(2026, 49, 7, "K2"))
+
+    def test_parse_code_from_before_brewhouses_were_in_it(self):
         self.assertEqual(codes.parse_code("B264907"), codes.BatchCode(2026, 49, 7))
 
     def test_parse_gives_back_what_format_took(self):
-        parsed = codes.parse_code(codes.format_code(2026, 5, 12))
-        self.assertEqual((parsed.year, parsed.week, parsed.number), (2026, 5, 12))
+        parsed = codes.parse_code(codes.format_code(2026, 5, "K1", 112))
+        self.assertEqual((parsed.year, parsed.week, parsed.brewhouse, parsed.number), (2026, 5, "K1", 112))
 
     def test_parse_refuses_other_shapes(self):
-        for bad in ("", "B26490", "B2649071", "b264907", "X264907", "B26-49-07", " B264907", None, 264907):
+        for bad in ("", "B26490", "B2649071", "b264907", "X264907", "B26-49-07", " B264907", None, 264907,
+                    "26W49-K2-07", "26W49-K2-0007", "26w49-K2-007", "26W49-k2-007", "26W49K2007"):
             with self.assertRaises(ValidationError, msg=repr(bad)):
                 codes.parse_code(bad)
 
     def test_parse_refuses_weeks_that_do_not_exist(self):
-        for bad in ("B260001", "B265401", "B275301"):
+        for bad in ("B260001", "B265401", "B275301", "26W00-K1-001", "26W54-K1-001"):
             with self.assertRaises(ValidationError, msg=bad):
                 codes.parse_code(bad)
 
@@ -47,20 +51,25 @@ class NextCodeTest(unittest.TestCase):
         self.conn = make_service(self).conn
 
     def test_first_code_of_a_week(self):
-        self.assertEqual(codes.next_code(self.conn, DAY), "B264901")
+        self.assertEqual(codes.next_code(self.conn, DAY, "K1"), "26W49-K1-001")
 
     def test_codes_count_up_within_a_week(self):
         days = (DAY, DAY, DAY + datetime.timedelta(days=3))
-        self.assertEqual([codes.next_code(self.conn, day) for day in days], ["B264901", "B264902", "B264903"])
+        self.assertEqual([codes.next_code(self.conn, day, "K1") for day in days],
+                         ["26W49-K1-001", "26W49-K1-002", "26W49-K1-003"])
+
+    def test_brewhouses_share_the_weeks_numbers(self):
+        made = [codes.next_code(self.conn, DAY, brewhouse) for brewhouse in ("K1", "K2", "K2", "K1")]
+        self.assertEqual(made, ["26W49-K1-001", "26W49-K2-002", "26W49-K2-003", "26W49-K1-004"])
 
     def test_number_starts_again_each_week(self):
-        codes.next_code(self.conn, DAY)
-        codes.next_code(self.conn, DAY)
-        self.assertEqual(codes.next_code(self.conn, DAY + datetime.timedelta(days=7)), "B265001")
-        self.assertEqual(codes.next_code(self.conn, DAY), "B264903")
+        codes.next_code(self.conn, DAY, "K1")
+        codes.next_code(self.conn, DAY, "K1")
+        self.assertEqual(codes.next_code(self.conn, DAY + datetime.timedelta(days=7), "K1"), "26W50-K1-001")
+        self.assertEqual(codes.next_code(self.conn, DAY, "K1"), "26W49-K1-003")
 
     def test_a_week_can_fill_up(self):
-        codes.next_code(self.conn, DAY)
+        codes.next_code(self.conn, DAY, "K1")
         self.conn.execute("UPDATE counters SET value = ?", (codes.MAX_NUMBER,))
         with self.assertRaises(Conflict):
-            codes.next_code(self.conn, DAY)
+            codes.next_code(self.conn, DAY, "K1")
diff --git a/tests/test_duty_return.py b/tests/test_duty_return.py
new file mode 100644
index 0000000..fb9f528
--- /dev/null
+++ b/tests/test_duty_return.py
@@ -0,0 +1,40 @@
+import importlib.util
+import os
+import unittest
+from decimal import Decimal
+
+from brewery.config import Settings
+from tests.helpers import load_season, load_two_brewhouses, make_service
+
+SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "scripts", "duty_return.py")
+spec = importlib.util.spec_from_file_location("duty_return", SCRIPT)
+duty_return = importlib.util.module_from_spec(spec)
+spec.loader.exec_module(duty_return)
+
+
+class DutyReturnTest(unittest.TestCase):
+    def setUp(self):
+        self.service = make_service(self)
+        load_season(self.service)
+
+    def test_month_of_old_codes(self):
+        runs, by_pack, alcohol = duty_return.collect(self.service.conn, "2026-11")
+        self.assertEqual((runs, by_pack), (5, {"KEG": 1700, "BTL": 2100, "CAN": 1500}))
+        self.assertEqual(alcohol, Decimal("265.3"))
+
+    def test_old_and_new_codes_are_both_on_the_return(self):
+        load_two_brewhouses(self.service)
+        runs, by_pack, alcohol = duty_return.collect(self.service.conn, "2026-12")
+        self.assertEqual((runs, by_pack), (3, {"KEG": 900, "CAN": 700}))
+        self.assertEqual(alcohol, Decimal("74.1"))
+
+    def test_pilot_brews_keyed_by_hand_are_left_out(self):
+        with self.service.conn:
+            self.service.conn.execute("INSERT INTO packaging_runs (batch_code, format, litres, packaged_on) "
+                                      "VALUES ('PILOT 3', 'KEG', 50, '2026-12-01')")
+        self.assertEqual(duty_return.collect(self.service.conn, "2026-12")[0], 1)
+
+    def test_render(self):
+        text = duty_return.render("2026-12", 1, {"KEG": 600}, Decimal("27"), Settings())
+        self.assertEqual(text.splitlines(), ["Beer duty return 2026-12", "Packaging runs: 1", "Litres packaged: 600",
+                                             "  KEG: 600", "Litres of pure alcohol: 27.00", "Duty due: 580.50"])
diff --git a/tests/test_exports.py b/tests/test_exports.py
index 54fc785..f983857 100644
--- a/tests/test_exports.py
+++ b/tests/test_exports.py
@@ -1,7 +1,7 @@
 import unittest
 
 from brewery import exports
-from tests.helpers import D, load_season, make_service
+from tests.helpers import D, load_season, load_two_brewhouses, make_service
 
 
 class DistributorExportTest(unittest.TestCase):
@@ -21,6 +21,12 @@ class DistributorExportTest(unittest.TestCase):
             for line in self.service.distributor_export(D(day)):
                 self.assertEqual(len(line), 29, line)
 
+    def test_codes_with_a_brewhouse_fill_the_batch_column_exactly(self):
+        load_two_brewhouses(self.service)
+        self.assertEqual(self.service.distributor_export(),
+                         ["B264801     KEG00060020261201", "26W49-K2-001CAN00070020261201",
+                          "26W49-K1-002KEG00030020261201"])
+
     def test_day_without_runs(self):
         self.assertEqual(self.service.distributor_export(D("2026-11-28")), [])
 
diff --git a/tests/test_kegs.py b/tests/test_kegs.py
index e727022..128c516 100644
--- a/tests/test_kegs.py
+++ b/tests/test_kegs.py
@@ -2,7 +2,7 @@ import unittest
 
 from brewery import kegs
 from brewery.errors import Conflict, NotFound, ValidationError
-from tests.helpers import D, load_season, make_service
+from tests.helpers import D, load_season, load_two_brewhouses, make_service
 
 
 class KegTest(unittest.TestCase):
@@ -61,6 +61,14 @@ class KegReturnsTest(unittest.TestCase):
         self.assertEqual((keg.status, keg.batch_code, keg.customer, keg.returned_on),
                          ("EMPTY", None, None, D("2026-12-01")))
 
+    def test_kegs_of_batches_with_brewhouse_codes_are_booked_in(self):
+        load_two_brewhouses(self.service)
+        self.service.ship_keg("KEG-0103", "26W49-K2-001", "The Heron")
+        result = self.service.import_keg_returns(["KEG-0103;26W49-K2-001;2026-12-01", "KEG-0101;B264601;2026-12-01",
+                                                  "KEG-0102;26W49-K2-01;2026-12-01"])
+        self.assertEqual(result, {"returned": 2, "skipped": 1})
+        self.assertEqual(self.service.get_keg("KEG-0103").status, "EMPTY")
+
     def test_comments_and_blank_lines_are_ignored(self):
         result = self.service.import_keg_returns(["# dock scanner 2", "", "  KEG-0101;B264601;2026-12-01  "])
         self.assertEqual(result, {"returned": 1, "skipped": 0})
diff --git a/tests/test_labels.py b/tests/test_labels.py
index 4fd8f73..5267a2c 100644
--- a/tests/test_labels.py
+++ b/tests/test_labels.py
@@ -10,10 +10,10 @@ class LabelTest(unittest.TestCase):
 
     def test_label_text(self):
         batch = self.service.start_batch("pale", "K1", 2000)
-        self.assertEqual(self.service.label(batch.code), {"batch": "B264901", "lines": [
+        self.assertEqual(self.service.label(batch.code), {"batch": "26W49-K1-001", "lines": [
             "MARROWFEN PALE",
             "Pale ale, 4.5% ABV",
-            "Batch B264901",
+            "Batch 26W49-K1-001",
             "Brewed week 49/2026",
             "Best before 2027-03-31",
         ]})
@@ -26,4 +26,4 @@ class LabelTest(unittest.TestCase):
     def test_each_batch_gets_its_own_code_on_the_label(self):
         self.service.start_batch("pale", "K1", 2000)
         second = self.service.start_batch("stout", "K1", 2000)
-        self.assertIn("Batch B264902", self.service.label(second.code)["lines"])
+        self.assertIn("Batch 26W49-K1-002", self.service.label(second.code)["lines"])
diff --git a/tests/test_recall.py b/tests/test_recall.py
index d6683ab..52c3e1d 100644
--- a/tests/test_recall.py
+++ b/tests/test_recall.py
@@ -2,7 +2,7 @@ import unittest
 
 from brewery import recall
 from brewery.errors import ValidationError
-from tests.helpers import load_season, make_service
+from tests.helpers import load_season, load_two_brewhouses, make_service
 
 
 class RecallTest(unittest.TestCase):
@@ -14,6 +14,15 @@ class RecallTest(unittest.TestCase):
         found = recall.batches_in_week(self.service.conn, 2026, 47)
         self.assertEqual([batch.code for batch in found], ["B264701", "B264702"])
 
+    def test_week_brewed_in_both_brewhouses(self):
+        load_two_brewhouses(self.service)
+        self.service.ship_keg("KEG-0107", "26W49-K1-002", "The Heron")
+        found = self.service.recall(2026, 49)
+        self.assertEqual([batch.code for batch in found["batches"]], ["26W49-K2-001", "26W49-K1-002"])
+        self.assertEqual((found["litres_packaged"], [keg.serial for keg in found["kegs"]]), (1000, ["KEG-0107"]))
+        self.assertEqual([batch.code for batch in recall.batches_in_week(self.service.conn, 2026, 48)],
+                         ["B264801", "B264802"])
+
     def test_week_with_no_batches(self):
         self.assertEqual(recall.batches_in_week(self.service.conn, 2026, 45), [])
 
diff --git a/tests/test_reports.py b/tests/test_reports.py
index dbdc259..10ced24 100644
--- a/tests/test_reports.py
+++ b/tests/test_reports.py
@@ -1,7 +1,7 @@
 import unittest
 
 from brewery import reports
-from tests.helpers import load_season, make_service
+from tests.helpers import load_season, load_two_brewhouses, make_service
 
 
 class ReportsTest(unittest.TestCase):
@@ -19,6 +19,14 @@ class ReportsTest(unittest.TestCase):
             {"week": "2026-W48", "litres": 600},
         ])
 
+    def test_packaged_by_brew_week_with_old_and_new_codes(self):
+        load_season(self.service)
+        load_two_brewhouses(self.service)
+        self.assertEqual(self.service.packaged_by_brew_week()[2:], [
+            {"week": "2026-W48", "litres": 600},
+            {"week": "2026-W49", "litres": 1000},
+        ])
+
     def test_brewhouse_output_leaves_out_dumped_batches(self):
         load_season(self.service)
         self.service.move_batch("B264702", "DUMPED")
diff --git a/tests/test_service.py b/tests/test_service.py
index 3738b78..e9df636 100644
--- a/tests/test_service.py
+++ b/tests/test_service.py
@@ -12,21 +12,22 @@ class StartBatchTest(unittest.TestCase):
 
     def test_start_batch(self):
         batch = self.service.start_batch("pale", "K1", 2000)
-        self.assertEqual((batch.code, batch.recipe_id, batch.brewhouse), ("B264901", "pale", "K1"))
+        self.assertEqual((batch.code, batch.recipe_id, batch.brewhouse), ("26W49-K1-001", "pale", "K1"))
         self.assertEqual((batch.brewed_on, batch.volume_litres, batch.status), (DAY, 2000, "FERMENTING"))
         self.assertEqual(batch.yeast_generation, 1)
 
     def test_batches_of_a_week_are_numbered_in_order(self):
         made = [self.service.start_batch(recipe, "K1", 1500) for recipe in ("pale", "lager", "stout")]
-        self.assertEqual([batch.code for batch in made], ["B264901", "B264902", "B264903"])
+        self.assertEqual([batch.code for batch in made], ["26W49-K1-001", "26W49-K1-002", "26W49-K1-003"])
 
     def test_next_week_starts_again(self):
         self.service.start_batch("pale", "K1", 2000)
         self.service.clock = FixedClock(DAY + datetime.timedelta(days=7))
-        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "B265001")
+        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "26W50-K1-001")
 
     def test_brewhouse_is_recorded(self):
-        self.assertEqual(self.service.start_batch("lager", "K2", 1800).brewhouse, "K2")
+        batch = self.service.start_batch("lager", "K2", 1800)
+        self.assertEqual((batch.brewhouse, batch.code), ("K2", "26W49-K2-001"))
 
     def test_unknown_brewhouse(self):
         with self.assertRaises(ValidationError) as caught:
@@ -45,7 +46,7 @@ class StartBatchTest(unittest.TestCase):
     def test_a_failed_start_uses_no_number(self):
         with self.assertRaises(NotFound):
             self.service.start_batch("porter", "K1", 2000)
-        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "B264901")
+        self.assertEqual(self.service.start_batch("pale", "K1", 2000).code, "26W49-K1-001")
 
     def test_get_batch(self):
         made = self.service.start_batch("pale", "K1", 2000)
diff --git a/tests/test_yeast.py b/tests/test_yeast.py
index 4afdb87..123209b 100644
--- a/tests/test_yeast.py
+++ b/tests/test_yeast.py
@@ -2,9 +2,10 @@ import unittest
 from dataclasses import replace
 
 from brewery import yeast
+from brewery.clock import FixedClock
 from brewery.config import Settings
 from brewery.errors import NotFound
-from tests.helpers import load_season, make_service
+from tests.helpers import D, load_season, load_two_brewhouses, make_service
 
 
 class YeastTest(unittest.TestCase):
@@ -27,6 +28,15 @@ class YeastTest(unittest.TestCase):
         status = self.service.yeast_status("ALE-1")
         self.assertEqual((status["latest_batch"], status["generation"], status["next_generation"]), ("B264801", 3, 4))
 
+    def test_latest_batch_is_the_newest_brewed_whatever_its_code_looks_like(self):
+        load_season(self.service)
+        load_two_brewhouses(self.service)
+        self.assertEqual(yeast.latest_batch(self.service.conn, "ALE-1").code, "26W49-K1-002")
+        self.assertEqual(yeast.latest_batch(self.service.conn, "LAG-2").code, "26W50-K1-001")
+        self.assertEqual(yeast.latest_batch(self.service.conn, "SAI-3").code, "B264702")
+        self.service.clock = FixedClock(D("2026-12-14"))
+        self.assertEqual(self.service.start_batch("pale", "K2", 2000).yeast_generation, 6)
+
     def test_dumped_batches_are_not_harvested(self):
         load_season(self.service)
         self.service.move_batch("B264801", "DUMPED")
```
