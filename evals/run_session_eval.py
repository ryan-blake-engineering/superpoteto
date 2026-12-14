#!/usr/bin/env python3
"""Run a multi-prompt session case through Claude Burst against one arm, and record every run.

Usage:
  python3 evals/run_session_eval.py --arm superpoteto --case marathon-in-parts --runs 1 --max-cost-usd 15
  python3 evals/run_session_eval.py --arm superpoteto --companion ../upstream/context-mode/plugins/claude-code \\
      --case marathon-in-parts --runs 4 --concurrency 2 --burst-compact-at 100000 --max-cost-usd 60

Each run scaffolds the case into ~/.cache/superpoteto-evals/sessions/<stamp>/<arm>-r<n>, tells Burst to compact
that repository at --burst-compact-at tokens, sends the case's prompts into one session, and waits between prompts
for any summary Burst is still writing, as a person pausing would. The override is removed afterwards.
Writes evals/results/<stamp>-session-<arm>/results.json. See evals/README.md, "Session cases through Claude Burst".
"""
import argparse
import concurrent.futures
import datetime
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import uuid

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "lib"))

import companion  # noqa: E402
import gateway  # noqa: E402
import metrics  # noqa: E402
import results  # noqa: E402
import run_eval  # noqa: E402
import session_run  # noqa: E402
import sessions  # noqa: E402
import staging  # noqa: E402

SESSION_CASES = HERE / "session-cases"
WORKSPACES = pathlib.Path.home() / ".cache" / "superpoteto-evals" / "sessions"
PROJECTS = pathlib.Path.home() / ".claude" / "projects"
CLAUDE = pathlib.Path.home() / ".local" / "bin" / "claude"
BURST_URL = "http://127.0.0.1:7777"
BURST_ADMIN = "http://127.0.0.1:7788"
BURST_LOG = pathlib.Path.home() / ".config" / "claude-burst" / "claude-burst.log"
BURST_METRICS = pathlib.Path.home() / ".config" / "claude-burst" / "metrics.jsonl"
TEMP_DIRS = ("/tmp/", "/private/tmp/", tempfile.gettempdir().rstrip("/") + "/",
             os.path.realpath(tempfile.gettempdir()).rstrip("/") + "/")
TOOLS = ("Bash", "Write", "Edit", "Read", "Grep", "Glob", "Skill", "Agent", "Task", "TodoWrite")
USER_MCP = pathlib.Path.home() / ".claude.json"
# Claude Code's built-in Artifacts server, which no user setting lists.
BUILT_IN_SERVERS = ("claude-artifacts",)
POLL_SECONDS = 10


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--arm", choices=run_eval.ARMS, required=True)
    parser.add_argument("--case", required=True, help="a folder under evals/session-cases")
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--concurrency", type=int, default=1)
    parser.add_argument("--model", default=run_eval.DEFAULT_MODEL)
    parser.add_argument("--max-cost-usd", type=float, required=True,
                        help="no new run starts once this much is spent; runs in flight finish")
    parser.add_argument("--burst-compact-at", type=int, default=100_000, metavar="TOKENS",
                        help="Burst's Compact at for each run's workspace (default 100000)")
    parser.add_argument("--summary-wait-seconds", type=int, default=360,
                        help="longest wait between prompts for a summary Burst is writing (default 360)")
    parser.add_argument("--companion", type=pathlib.Path, metavar="PLUGIN_DIR",
                        help="also load this plugin, for example context-mode, as itself beside the arm")
    parser.add_argument("--upstream", type=pathlib.Path, help="cursor/plugins clone, for --arm pstack")
    return parser.parse_args(argv)


def burst_post(repo, compact_at):
    url, body, headers = session_run.override_request(BURST_ADMIN, repo, compact_at)
    with urllib.request.urlopen(urllib.request.Request(url, data=body, headers=headers, method="POST"), timeout=10) as r:
        return json.loads(r.read()).get("ok")


def log_events(session_id):
    if not BURST_LOG.exists():
        return []
    with open(BURST_LOG, errors="replace") as fh:
        return session_run.burst_events(fh, session_id)


def wait_for_summary(session_id, limit_seconds):
    """Wait while Burst is still writing this session's summary. Returns the seconds waited."""
    waited = 0
    while waited < limit_seconds and session_run.compaction_pending(log_events(session_id)):
        time.sleep(POLL_SECONDS)
        waited += POLL_SECONDS
    return waited


def scaffold(case, workspace):
    workspace.mkdir(parents=True)
    subprocess.run(["sh", str(case["scaffold"])], cwd=workspace, check=True, capture_output=True, timeout=600)


def run_check(case, workspace, dest):
    copy = results.copy_workspace(workspace, dest)
    try:
        done = subprocess.run(["sh", str(case["check"])], cwd=copy, capture_output=True, text=True,
                              timeout=run_eval.CHECK_TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired:
        return False, "check.sh timed out", None, copy
    output = done.stdout + done.stderr
    tail = "\n".join(output.strip().splitlines()[-run_eval.CHECK_TAIL_LINES:])
    return done.returncode == 0, tail, results.subchecks(output), copy


def transcript_figures(session_id):
    found = sorted(PROJECTS.glob(f"*/{session_id}.jsonl"))
    if not found:
        return {"transcript": None}
    rows = sessions.load(found[0])
    figures = sessions.summarize(rows)
    return {"transcript": str(found[0]), "peak_context": figures["peak_context"], "calls": figures["calls"],
            "claude_compactions": figures["compactions"], "context_drops": figures["unexplained_drops"],
            "models": figures["models"], "claude_version": figures["claude_version"],
            "tool_output_chars": metrics.tool_output_chars(rows)}


def run_session(case, index, ctx):
    """One run: scaffold, override, every prompt in one session, then the check. Returns its row."""
    workspace = ctx["root"] / f"{ctx['label']}-r{index}"
    data_dir = ctx["root"] / f"{ctx['label']}-r{index}.data"
    session_id = str(uuid.uuid4())
    row = {"case": case["name"], "run": index, "session_id": session_id, "workspace_path": str(workspace),
           "prompts": [], "error": None, "cost_usd": 0.0}
    scaffold(case, workspace)
    data_dir.mkdir()
    burst_post(workspace, ctx["compact_at"])
    env = session_run.session_env(os.environ, BURST_URL, data_dir=data_dir)
    try:
        for n, prompt in enumerate(case["prompts"]):
            waited = wait_for_summary(session_id, ctx["summary_wait"]) if n else 0
            started = time.time()
            args = session_run.claude_args(CLAUDE, staging.rewrite_prompt(prompt, ctx["arm"]), session_id=session_id,
                                           first=n == 0, plugin_dirs=ctx["plugins"], model=ctx["model"],
                                           tools=ctx["tools"], denied_servers=ctx["denied"])
            try:
                done = subprocess.run(args, cwd=workspace, env=env, capture_output=True, text=True,
                                      timeout=case["timeout_seconds"])
                outcome = session_run.prompt_outcome(done.stdout, done.returncode)
            except subprocess.TimeoutExpired:
                outcome = {"cost_usd": 0, "seconds": case["timeout_seconds"], "turns": None, "session_id": None,
                           "error": "prompt timed out"}
            outcome = {**outcome, "waited_for_summary_seconds": waited, "wall_seconds": round(time.time() - started),
                       "burst_events_so_far": session_run.compaction_counts(log_events(session_id))}
            row["prompts"].append(outcome)
            row["cost_usd"] = session_run.session_cost([p["cost_usd"] for p in row["prompts"]])["total"]
            if outcome["error"]:
                row["error"] = f"prompt {n + 1}: {outcome['error']}"
                break
    finally:
        burst_post(workspace, None)
    events = log_events(session_id)
    passed, tail, subs, copy = run_check(case, workspace, ctx["out"] / "workspaces" / f"run-{index}")
    with open(BURST_METRICS, errors="replace") as fh:
        metered = session_run.burst_cost(fh, session_id)
    return {**row, "burst": session_run.compaction_counts(events), "burst_events": events, "burst_metered": metered,
            "check_passed": passed and not row["error"], "check_output": tail, "subchecks": subs,
            "workspace": str(copy), **transcript_figures(session_id)}


def print_rows(rows):
    print(f"{'run':>3} {'pass':>4} {'cost $':>7} {'peak':>8} {'calls':>5} {'burst applied':>13} {'drops':>5}  failed checks")
    for r in sorted(rows, key=lambda r: r["run"]):
        failed = [line[6:80] for line in (r.get("check_output") or "").splitlines() if line.startswith("FAIL:")]
        print(f"{r['run']:>3} {'yes' if r['check_passed'] else 'no':>4} {r['cost_usd']:>7.2f} {r.get('peak_context') or 0:>8,} "
              f"{r.get('calls') or 0:>5} {r['burst']['applied']:>13} {r.get('context_drops') or 0:>5}  "
              f"{r['error'] or '; '.join(failed)}")


def main(argv):
    args = parse_args(argv)
    case = session_run.load_case(SESSION_CASES / args.case, run_eval.CASES)
    state = gateway.burst_state(str(WORKSPACES))
    if not state or not state.get("running"):
        sys.exit("Claude Burst is not running; session cases measure it, so start it first")
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    name = companion.plugin_name(args.companion) if args.companion else None
    label = run_eval.run_label(args.arm, name and {"name": name})
    root = WORKSPACES / stamp
    session_run.check_workspace_root(root, TEMP_DIRS)
    out = HERE / "results" / f"{stamp}-session-{label}"
    out.mkdir(parents=True)
    spent, lock = [0.0], threading.Lock()
    with tempfile.TemporaryDirectory(prefix="superpoteto-session-") as tmp:
        tmp = pathlib.Path(tmp)
        upstream = args.upstream or run_eval.default_upstream()
        sha = run_eval.upstream_commit(upstream)
        tree = run_eval.plugin_tree(args.arm, tmp, upstream, sha)
        no_cases = tmp / "no-cases"
        no_cases.mkdir()
        stage = staging.stage_arm(tree, no_cases, tmp / "stage" / args.arm, plugin_name=args.arm)
        plugins, info = [stage], None
        if args.companion:
            source = args.companion.resolve()
            manifest = json.loads((source / companion.MANIFEST).read_text())
            info = {"name": manifest["name"], "version": manifest.get("version"), "path": str(source),
                    "tools": session_run.plugin_tools(source)}
            plugins.append(source)
        ctx = {"root": root, "label": label, "arm": args.arm, "plugins": plugins, "model": args.model, "out": out,
               "compact_at": args.burst_compact_at, "summary_wait": args.summary_wait_seconds,
               "tools": [*TOOLS, *(info["tools"] if info else [])],
               "denied": session_run.denied_servers(USER_MCP, BUILT_IN_SERVERS)}

        def guarded(index):
            with lock:
                if spent[0] >= args.max_cost_usd:
                    return None
            row = run_session(case, index, ctx)
            with lock:
                spent[0] += row["cost_usd"]
            print(f"run {index}: {'pass' if row['check_passed'] else 'fail'}, ${row['cost_usd']:.2f}", flush=True)
            return row

        with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as pool:
            rows = [r for r in pool.map(guarded, range(args.runs)) if r is not None]
    record = {"arm": args.arm, "case": case["name"], "model": args.model, "companion": info,
              "superpoteto_commit": run_eval.git("rev-parse", "HEAD"), "started": stamp,
              "burst": {"compact_at": args.burst_compact_at, "summary_wait_seconds": args.summary_wait_seconds,
                        "state": state},
              "cost_usd": round(spent[0], 2), "passed": sum(r["check_passed"] for r in rows), "runs": rows}
    (out / "results.json").write_text(json.dumps(record, indent=1) + "\n")
    print_rows(rows)
    print(f"\n{record['passed']}/{len(rows)} passed, ${record['cost_usd']:.2f}\nresults: {out / 'results.json'}")


if __name__ == "__main__":
    main(sys.argv[1:])
