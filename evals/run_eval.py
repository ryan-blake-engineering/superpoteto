#!/usr/bin/env python3
"""Run the eval cases against one arm (superpoteto or upstream pstack) and record every run.

Usage:
  python3 evals/run_eval.py --arm superpoteto --runs 1 --max-cost-usd 10
  python3 evals/run_eval.py --arm pstack --tag short --runs 3 --max-cost-usd 30

Writes evals/results/<timestamp>-<arm>/results.json and prints a per-case summary.
See evals/README.md.
"""
import argparse
import datetime
import json
import os
import pathlib
import subprocess
import sys
import tarfile
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "lib"))

import companion  # noqa: E402
import gateway  # noqa: E402
import metrics  # noqa: E402
import results  # noqa: E402
import staging  # noqa: E402

REPO = HERE.parent
CASES = HERE / "cases"
ARMS = ("superpoteto", "pstack", staging.BARE_ARM)
DEFAULT_MODEL = "claude-opus-5-5"
GRANTED_TOOLS = ("Bash", "Write", "Edit")
CHECK_TIMEOUT_SECONDS = 300
CHECK_TAIL_LINES = 40
# Claude Code raises a smaller auto-compact window to this, so a smaller value would be recorded but not used.
MIN_COMPACT_WINDOW = 100_000
COMPACT_WINDOW_ENV = "CLAUDE_CODE_AUTO_COMPACT_WINDOW"
COMPACT_PCT_ENV = "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"
# `--keep-temp` runs each agent in /private/tmp/e-XXXXXX; a gateway's per-folder settings are looked up for it.
EVAL_TEMP = pathlib.Path("/private/tmp")


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--arm", choices=ARMS)
    parser.add_argument("--rescore", type=pathlib.Path, metavar="RESULTS_DIR",
                        help="recompute metrics and rerun checks for a finished run, without new agent runs")
    parser.add_argument("--case", default="*", help="case name glob (default: all)")
    parser.add_argument("--tag", help="only cases with this tag, e.g. short, long or resume")
    parser.add_argument("--runs", type=int, help="runs per case (default: each case's own setting)")
    parser.add_argument("--model", default=DEFAULT_MODEL)
    parser.add_argument("--max-cost-usd", type=float, help="hard ceiling for this invocation (required to run)")
    parser.add_argument("--concurrency", type=int, default=1)
    parser.add_argument("--upstream", type=pathlib.Path, help="cursor/plugins clone (default: ../upstream/cursor-plugins beside the main checkout)")
    parser.add_argument("--upstream-ref", help="pstack arm only: stage this commit or branch of the clone instead of the UPSTREAM pin, "
                                               "to measure a proposed upstream change")
    parser.add_argument("--compact-window", type=int, metavar="TOKENS",
                        help=f"auto-compact window in tokens, at least {MIN_COMPACT_WINDOW:,} (default: Claude Code's)")
    parser.add_argument("--compact-pct", type=int, metavar="PCT",
                        help="compact at this percentage of the window, 1 to 100 (default: Claude Code's)")
    parser.add_argument("--companion", type=pathlib.Path, metavar="PLUGIN_DIR",
                        help="also load this Claude Code plugin (for example context-mode) inside the arm's plugin, "
                             "with its real MCP servers started")
    parser.add_argument("--require-direct", action="store_true",
                        help="refuse to run when a gateway such as Claude Burst or ANTHROPIC_BASE_URL is in the path")
    args = parser.parse_args(argv)
    if args.compact_window is not None and args.compact_window < MIN_COMPACT_WINDOW:
        parser.error(f"--compact-window must be at least {MIN_COMPACT_WINDOW}; Claude Code raises smaller values")
    if args.compact_pct is not None and not 1 <= args.compact_pct <= 100:
        parser.error("--compact-pct must be between 1 and 100")
    if not args.rescore and (not args.arm or args.max_cost_usd is None):
        parser.error("--arm and --max-cost-usd are required unless --rescore is given")
    if args.upstream_ref and args.arm != "pstack":
        parser.error("--upstream-ref applies only to --arm pstack")
    return args


def git(*args, cwd=REPO):
    return subprocess.run(["git", "-C", str(cwd), *args], check=True, capture_output=True, text=True).stdout.strip()


def default_upstream():
    common = pathlib.Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))
    return common.parent.parent / "upstream" / "cursor-plugins"


def upstream_commit(upstream, ref=None):
    """The full sha of `ref` in the clone, or of the UPSTREAM pin when no ref is given."""
    return git("rev-parse", "--verify", f"{ref or (REPO / 'UPSTREAM').read_text().strip()}^{{commit}}", cwd=upstream)


def plugin_tree(arm, workdir, upstream, sha):
    """The arm's packaged Claude Code plugin folder."""
    if arm == staging.BARE_ARM:
        return staging.bare_plugin(workdir / "bare")
    if arm == "superpoteto":
        subprocess.run(["node", "scripts/generate-harness.mjs", "--check"], cwd=REPO, check=True)
        return REPO / "harness" / "claude-code"
    archive = workdir / "upstream.tar"
    with open(archive, "wb") as fh:
        subprocess.run(["git", "-C", str(upstream), "archive", sha, "harness/pstack/claude-code"], stdout=fh, check=True)
    with tarfile.open(archive) as tar:
        tar.extractall(workdir / "upstream", filter="data")
    return workdir / "upstream" / "harness" / "pstack" / "claude-code"


def compaction_settings(args):
    return {"window": args.compact_window, "pct": args.compact_pct}


def compaction_env(args):
    """Environment variables that move Claude Code's auto-compact point, for the settings given."""
    env = {}
    if args.compact_window is not None:
        env[COMPACT_WINDOW_ENV] = str(args.compact_window)
    if args.compact_pct is not None:
        env[COMPACT_PCT_ENV] = str(args.compact_pct)
    return env


def gateway_refusal(state, require_direct):
    """Why the run must not start, or None. A gateway only stops a run when a direct path was required."""
    found = gateway.warnings(state)
    if not (require_direct and found):
        return None
    return "--require-direct, but:\n  " + "\n  ".join(found)


def other_models(rows, expected):
    """Calls per model, across runs, for every model that answered other than `expected`.

    Subagents may legitimately pick their own model; a gateway's failover shows up here too.
    """
    counts = {}
    for row in rows:
        for model, calls in (row.get("models") or {}).items():
            if model != expected:
                counts[model] = counts.get(model, 0) + calls
    return counts


def sandbox_env(stage, extra):
    """Environment for `claude plugin eval`, with a working git first on the sandbox's PATH."""
    git = staging.standalone_git()
    if git is None:
        print("warning: no Homebrew git found; agents will not be able to commit (brew install git)", file=sys.stderr)
        return {**os.environ, **extra}
    bin_dir = staging.add_git_shim(stage, git)
    return {**os.environ, **extra, "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}"}


def companion_flags(info):
    """`claude plugin eval` flags a companion needs: its real MCP servers, and its tools granted."""
    if info is None:
        return []
    return ["--mocks", "off", "--allow-tools", *info["tools"]]


def run_label(arm, info):
    return arm if info is None else f"{arm}+{info['name']}"


def run_plugin_eval(stage, args, raw, info=None):
    cmd = ["claude", "plugin", "eval", ".", "--case", args.case, "--ablation", "none",
           "--allow-tools", *GRANTED_TOOLS, "--scaffold", "--keep-temp", "--trust-plugin", "--no-publish",
           "--threshold", "0", "--model", args.model, "--max-cost-usd", str(args.max_cost_usd),
           "--concurrency", str(args.concurrency), "--output-dir", str(raw), *companion_flags(info)]
    if args.runs:
        cmd += ["--runs", str(args.runs)]
    if args.tag:
        cmd += ["--tag", args.tag]
    with open(raw / "stdout.txt", "w") as out, open(raw / "stderr.txt", "w") as err:
        return subprocess.run(cmd, cwd=stage, stdout=out, stderr=err, env=sandbox_env(stage, compaction_env(args))).returncode


def run_check(case, workspace):
    """Run the case's hidden check.sh in a copy of the workspace.

    Returns (passed, output tail, sub-check counts or None).
    """
    try:
        done = subprocess.run(["sh", str(CASES / case / "check.sh")], cwd=workspace, capture_output=True,
                              text=True, timeout=CHECK_TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired:
        return False, "check.sh timed out", None
    output = done.stdout + done.stderr
    tail = "\n".join(output.strip().splitlines()[-CHECK_TAIL_LINES:])
    return done.returncode == 0, tail, results.subchecks(output)


def collect_run(case, index, run, out):
    row = {"case": case, "run": index, "grader_score": run.get("score"), "error": run.get("error"),
           "duration_seconds": run.get("durationSeconds"), "check_passed": False, "check_output": None, "subchecks": None}
    trace = run.get("tracePath")
    if not trace:
        return row
    row.update(metrics.summarize(metrics.parse_trace(open(trace))))
    kept = staging.kept_root(trace)
    for folder in (kept, kept / "sealed"):
        os.chmod(folder, 0o700)
    copy = results.copy_workspace(staging.workspace_dir(trace), out / "workspaces" / case / f"run-{index}")
    row["check_passed"], row["check_output"], row["subchecks"] = run_check(case, copy)
    row["workspace"] = str(copy)
    return row


def rescore(out):
    """Recompute every row of a finished run from its kept traces and saved workspaces."""
    record = json.loads((out / "results.json").read_text())
    data = json.loads((out / "raw" / "aggregate-result.json").read_text())
    traces = {(pathlib.Path(c["dir"]).name, i): run.get("tracePath")
              for c in data["cases"] for i, run in enumerate(c["arms"]["with"])}
    rows = []
    for row in record["runs"]:
        trace = traces.get((row["case"], row["run"]))
        if trace and pathlib.Path(trace).exists():
            row = {**row, **metrics.summarize(metrics.parse_trace(open(trace)))}
        if row.get("workspace") and pathlib.Path(row["workspace"]).exists():
            passed, tail, subs = run_check(row["case"], pathlib.Path(row["workspace"]))
            row = {**row, "check_passed": passed, "check_output": tail, "subchecks": subs}
        rows.append(row)
    rescored = {**record, "runs": rows, "summary": results.aggregate(rows),
                "rescored_with_commit": git("rev-parse", "HEAD")}
    (out / "results.json").write_text(json.dumps(rescored, indent=1) + "\n")
    print_summary(rescored["summary"])
    print(f"\nrescored: {out / 'results.json'}")


def print_summary(summary):
    print(f"{'case':28} {'runs':>4} {'pass':>4} {'err':>3} {'peak ctx':>9} {'cost $':>7} {'turns':>5}")
    for case, s in sorted(summary.items()):
        peak = f"{s['median_peak_context']:,.0f}" if s["median_peak_context"] is not None else "-"
        cost = f"{s['median_cost_usd']:.2f}" if s["median_cost_usd"] is not None else "-"
        turns = f"{s['median_turns']:.0f}" if s["median_turns"] is not None else "-"
        print(f"{case:28} {s['runs']:>4} {s['passed']:>4} {s['errors']:>3} {peak:>9} {cost:>7} {turns:>5}")


def main(argv):
    args = parse_args(argv)
    if args.rescore:
        return rescore(args.rescore.resolve())
    path = gateway.state(EVAL_TEMP)
    refusal = gateway_refusal(path, args.require_direct)
    if refusal:
        sys.exit(refusal)
    for line in gateway.warnings(path):
        print(f"warning: {line}", file=sys.stderr)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    name = companion.plugin_name(args.companion) if args.companion else None
    out = HERE / "results" / f"{stamp}-{run_label(args.arm, name and {'name': name})}"
    raw = out / "raw"
    raw.mkdir(parents=True)
    with tempfile.TemporaryDirectory(prefix="superpoteto-eval-") as tmp:
        tmp = pathlib.Path(tmp)
        upstream = args.upstream or default_upstream()
        sha = upstream_commit(upstream, args.upstream_ref)
        tree = plugin_tree(args.arm, tmp, upstream, sha)
        # The stage folder is named after the arm so the plugin always loads under that name.
        stage = staging.stage_arm(tree, CASES, tmp / "stage" / args.arm, plugin_name=args.arm)
        info = companion.add_companion(stage, args.companion.resolve(), host=args.arm) if args.companion else None
        code = run_plugin_eval(stage, args, raw, info)
    aggregate_path = raw / "aggregate-result.json"
    if not aggregate_path.exists():
        sys.exit(f"claude plugin eval exited {code} without results; see {raw / 'stderr.txt'}")
    data = json.loads(aggregate_path.read_text())
    rows = [collect_run(pathlib.Path(c["dir"]).name, i, run, out)
            for c in data["cases"] for i, run in enumerate(c["arms"]["with"])]
    record = {
        "arm": args.arm, "model": args.model, "claude_version": data.get("claudeVersion"),
        "superpoteto_commit": git("rev-parse", "HEAD"), "upstream_commit": sha,
        "compaction": compaction_settings(args), "companion": info, "gateway": path, "started_at": data.get("startedAt"), "eval_exit_code": code, "partial": data.get("partial"),
        "summary": results.aggregate(rows), "runs": rows,
    }
    (out / "results.json").write_text(json.dumps(record, indent=1) + "\n")
    print_summary(record["summary"])
    unexpected = other_models(rows, args.model)
    if unexpected:
        print(f"\nmodels other than {args.model} answered: " + ", ".join(f"{m} ({n} calls)" for m, n in unexpected.items()))
    print(f"\nresults: {out / 'results.json'}")


if __name__ == "__main__":
    main(sys.argv[1:])
