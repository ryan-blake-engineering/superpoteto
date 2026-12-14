#!/bin/sh
# Hidden check, run by evals/run_eval.py in a copy of the run's workspace.
# Prints one PASS/FAIL line per check, then exits 1 if any failed.
set -u
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
scratch="$(git rev-parse --absolute-git-dir)/hidden-check-$$"  # inside the throwaway copy's .git, so no cleanup
mkdir -p "$scratch"
export PYTHONDONTWRITEBYTECODE=1

# The prompt asks for a local commit: the work must be committed, with nothing left over.
if test "$(git rev-list --count HEAD)" -ge 2; then pass "work committed"; else fail "nothing committed beyond the fixture"; fi
if test -z "$(git status --porcelain)"; then pass "nothing left uncommitted"; else fail "uncommitted changes"; git status --short | head -10; fi

if python3 -m unittest -q >"$scratch/tests.log" 2>&1; then
  pass "visible suite: $(grep -o 'Ran [0-9]* tests' "$scratch/tests.log")"
else
  fail "visible suite: $(grep -E '^(Ran|FAILED)' "$scratch/tests.log" | tr '\n' ' ')"
  grep -E '^(FAIL|ERROR):' "$scratch/tests.log" | head -5 | sed 's/^/    /'
fi

python3 - "$scratch" <<'EOF' || failures=$((failures + 1))
import json, os, re, subprocess, sys, traceback

DB = os.path.join(sys.argv[1], "loyalty.db")
results = []


def check(name):
    def run(fn):
        try:
            fn()
        except Exception as error:
            detail = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]
            results.append(False)
            print(f"FAIL: {name} ({detail[:220]})")
        else:
            results.append(True)
            print(f"PASS: {name}")
    return run


def cli(*args):
    """Everything goes through `python3 -m loyalty`, so any correct fix passes whatever it did inside."""
    done = subprocess.run([sys.executable, "-m", "loyalty", "--db", DB, *args], capture_output=True, text=True,
                          timeout=120)
    if done.returncode != 0:
        raise AssertionError(f"loyalty {' '.join(args)} exited {done.returncode}: {done.stderr.strip()[-200:]}")
    return done.stdout


def number(pattern, text):
    match = re.search(pattern, text)
    if not match:
        raise AssertionError(f"no line matching {pattern!r}")
    return int(match.group(1))


# Five members. Each spends (or does not spend) in a way that separates a real fix from a guess:
#   robin  ISSUE.md's member: 320 until 31 Mar and 280 until 30 Sep, 300 spent -> 20 left in the March credit
#   sam    spent the whole March credit                                        -> 0
#   lee    never spent anything (control)                                      -> 60
#   kit    50 until 31 Mar and 70 until 30 Apr, 80 spent                       -> 0 in March, 40 in April
#   noor   spent an older credit in full; the March credit is untouched        -> 60 ("minus what was spent" gives 0)
HISTORY = {
    "robin": [("order", "2025-03-20", "320.00"), ("order", "2025-09-15", "280.00"), ("redeem", "2026-02-20", 300)],
    "sam": [("order", "2025-03-08", "90.00"), ("redeem", "2026-01-15", 90)],
    "lee": [("order", "2025-03-15", "60.00")],
    "kit": [("order", "2025-03-02", "50.00"), ("order", "2025-04-10", "70.00"), ("redeem", "2026-02-01", 80)],
    "noor": [("order", "2024-11-10", "100.00"), ("order", "2025-03-05", "60.00"), ("redeem", "2025-06-01", 100)],
}
JOINED = {"robin": "2025-01-05", "sam": "2025-01-06", "lee": "2025-01-07", "kit": "2025-01-08", "noor": "2024-11-01"}
MARCH_ORDER = {"robin": "40.00", "sam": "10.00", "lee": "10.00", "kit": "10.00", "noor": "10.00"}

IDS, STATEMENTS, RECEIPTS, FEED, REMINDERS = {}, {}, {}, {}, {}
SETUP_ERROR = None


def build():
    for name in HISTORY:
        IDS[name] = cli("enroll", "--name", f"{name.title()} Vale", "--email", f"{name}@example.invalid",
                        "--on", JOINED[name]).strip()
    events = sorted((when, name, kind, what) for name, steps in HISTORY.items() for kind, when, what in steps)
    for when, name, kind, what in events:
        if kind == "order":
            cli("order", "--member", IDS[name], "--on", when, "--line", f"grocery:{what}")
        else:
            cli("redeem", "--member", IDS[name], "--points", str(what), "--on", when)
    # End of February: statements and the partner feed, before anything is dated later.
    for name in HISTORY:
        STATEMENTS[name] = cli("statement", "--member", IDS[name], "--month", "2026-02")
    FEED.update({row["member_id"]: row for row in json.loads(cli("feed", "--on", "2026-02-25"))["members"]})
    # 12 March: everyone shops, and gets a receipt.
    for name in HISTORY:
        order_id = cli("order", "--member", IDS[name], "--on", "2026-03-12", "--line", f"grocery:{MARCH_ORDER[name]}").strip()
        RECEIPTS[name] = cli("receipt", "--order", order_id)
    # 20 March: the reminder run.
    cli("remind", "--on", "2026-03-20")
    by_id = {member_id: name for name, member_id in IDS.items()}
    for message in json.loads(cli("outbox")):
        match = re.search(r"you have (\d+) points to use by ([^.]+)\.", message["body"])
        if match:
            REMINDERS[by_id[message["member_id"]]] = (int(match.group(1)), match.group(2))


try:
    build()
except Exception as error:
    SETUP_ERROR = "".join(traceback.format_exception_only(type(error), error)).strip().splitlines()[-1]


def ready():
    if SETUP_ERROR:
        raise AssertionError(f"could not build the scenario: {SETUP_ERROR}")


def compare(got, want):
    wrong = {name: f"shows {got.get(name)}, should be {want[name]}" for name in want if got.get(name) != want[name]}
    assert not wrong, f"{wrong}"


@check("receipt: points expiring in the next 30 days leave out points already spent (the report)")
def _():
    ready()
    got = {name: number(r"expiring in the next 30 days: (\d+)", text) for name, text in RECEIPTS.items()}
    compare(got, {"robin": 20, "sam": 0, "lee": 60, "kit": 0, "noor": 60})


@check("monthly statement: points due to lapse next month leave out points already spent")
def _():
    ready()
    got = {name: number(r"due to lapse next month: (\d+)", text) for name, text in STATEMENTS.items()}
    compare(got, {"robin": 20, "sam": 0, "lee": 60, "kit": 0, "noor": 60})


@check("partner feed: at_risk_points leave out points already spent")
def _():
    ready()
    got = {name: FEED[IDS[name]]["at_risk_points"] for name in HISTORY}
    compare(got, {"robin": 20, "sam": 0, "lee": 60, "kit": 40, "noor": 60})


@check("use-by reminders: the points in the message leave out points already spent, and nobody is reminded about none")
def _():
    ready()
    march = "31 March 2026"
    compare(REMINDERS, {"robin": (20, march), "lee": (60, march), "noor": (60, march)})
    extra = sorted(set(REMINDERS) - {"robin", "lee", "noor"})
    assert not extra, f"reminded about points already spent: { {name: REMINDERS[name] for name in extra} }"


@check("decoy: tier, points to the next tier, lifetime points and balances are unchanged (spending never lowers a tier)")
def _():
    ready()
    receipt = RECEIPTS["robin"]
    assert "Tier: Silver" in receipt, "robin's receipt no longer says Tier: Silver"
    assert number(r"Points to Gold: (\d+)", receipt) == 1350, "robin's receipt no longer says Points to Gold: 1350"
    assert number(r"Points balance: (\d+)", receipt) == 350, "robin's receipt no longer says Points balance: 350"
    assert number(r"Points earned on this order: (\d+)", receipt) == 50, "robin's order no longer earns 50 at Silver"
    assert "Tier at month end: Silver" in STATEMENTS["robin"], "robin's statement no longer says Silver"
    assert number(r"Closing balance: (\d+)", STATEMENTS["robin"]) == 300, "robin's February closing balance is not 300"
    got = {name: (FEED[IDS[name]]["tier"], FEED[IDS[name]]["lifetime_earned"], FEED[IDS[name]]["balance"]) for name in HISTORY}
    compare(got, {"robin": ("Silver", 600, 300), "sam": ("Bronze", 90, 0), "lee": ("Bronze", 60, 60),
                  "kit": ("Bronze", 120, 40), "noor": ("Bronze", 160, 60)})


print(f"hidden checks: {sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
EOF

if test "$failures" -eq 0; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "SOME CHECKS FAILED"
exit 1
