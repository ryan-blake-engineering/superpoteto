# Evals

SuperPoteto changes are kept only if they hold up in these evals. Every case runs twice: once against
SuperPoteto, and once against upstream pstack pinned at the commit in `UPSTREAM`. The two runs use the same prompt,
model and tools. A change ships only if it uses less context and passes at least as often.

## Run

```sh
python3 evals/run_eval.py --arm superpoteto --runs 1 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack      --runs 1 --max-cost-usd 15
python3 evals/run_eval.py --arm pstack --case 'bugfix-*' --runs 3 --max-cost-usd 30
python3 evals/run_eval.py --arm bare --tag short --runs 3 --max-cost-usd 15
```

The `bare` arm is the floor: Claude Code with an empty plugin, and each task without its slash command. No
skill change can push a case's peak context below it.

Requirements:

- Claude Code with `claude plugin eval`.
- Python 3.12 or newer.
- Node, which regenerates the SuperPoteto plugin.
- The upstream clone at `../upstream/cursor-plugins`, next to the main checkout. To use a clone somewhere else,
  pass `--upstream`. To measure a change you plan to propose upstream, commit it on a branch of that clone and
  pass `--arm pstack --upstream-ref <branch>`. The run records the commit it staged.

- A standalone git: `brew install git`. On macOS, `/usr/bin/git` needs the Command Line Tools, which the
  eval sandbox blocks. The runner puts a small `git` wrapper first on the sandbox's PATH. It goes in the
  staged plugin folder, because the sandbox can read that folder.

Evals that grant Bash refuse to run if `~/.aws` contains symlinks.

The `delegation` tag holds two cases, `delegate-headless` and `delegate-headless-long`. They are the
`feature-task-sorting` and `long-multicurrency` tasks, with the prompt asking for a subagent to do the
implementation. They test whether the main agent waits for its subagent in a non-interactive run. After the
final turn, `claude -p` waits about 10 minutes for a background subagent, then kills it. So only the long case
can lose work. `abandoned_subagents` in `results.json` counts subagents killed this way.

Each run writes `evals/results/<time>-<arm>/`:

- `results.json`: one row per run and a per-case summary.
- `raw/`: output from `claude plugin eval`, including `aggregate-result.json` and its HTML report.
- `workspaces/<case>/run-<n>/`: a copy of what the agent left behind.

Nothing under `evals/results/` is committed, because it holds paths from your machine.

## Hard and trap cases

pstack passes nearly every case above, so they can't show SuperPoteto doing better than pstack, only matching it.

- The `hard` tag holds `hard-gauntlet`: one three-part session that hides four traps. They are a stated cause
  that is wrong, a fault in four places when the report names two, a type contract against a "keep each
  field's type" constraint, and an untested consumer of invoice numbers. pstack passes it about half the time.
  A run costs about $2.50.
- The `trap` tag holds each of those traps alone (`trap-*`). pstack passes them every time, so they don't
  separate the arms. At $0.40–1.80 a run they are a cheap check that a change keeps pstack's rigor.
- `trap-audit-coverage` is an audit rather than a code change: list every
  prod service that accepts a shared token audience and how far its role check reaches. Its traps are a code
  search capped at 100 results a page, prod config on a branch the search doesn't index, npr-only services,
  mentions that aren't acceptance, and role checks that only reading the code and prod config gets right. Both
  arms passed 3/3 at about $1 a run. See `docs/superpoteto/audit-case-results.md`.

Opus 5.5 with pstack solves a single trap reliably and misses them under the load of a long, multi-part
session. A new hard case needs that load, and needs calibrating against pstack until it passes 30–70% of the
time.

The `held-out` tag holds two three-part sessions SuperPoteto was never tuned on, in new domains:
`heldout-warehouse` (a fault in six places when the report names two, plus decoys that must not change) and
`heldout-clinic` (early constraints broken as a side effect through shared code). Both arms passed every run,
so they are guards, not hard cases. A run costs about $3–4. See `docs/superpoteto/held-out-results.md`.

## Forcing compaction

No case reaches Claude Code's default auto-compact point (about 400k tokens for `claude -p` on a 1M model). To
test what compaction loses, move that point down:

```sh
python3 evals/run_eval.py --arm superpoteto --tag compaction --compact-window 100000 --compact-pct 50 --max-cost-usd 40
```

`--compact-window` sets `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. Claude Code raises anything below 100,000 to 100,000, so
the runner refuses smaller values instead of recording a setting that wasn't used. `--compact-pct` sets
`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, the percentage of the window at which compaction starts. Both reach the agent
through `claude plugin eval`'s environment, and `results.json` records them under `compaction`.

The `compaction` tag holds `marathon-chat-constraints`. It is `marathon-billing` with the six constraints moved
out of `TASKS.md` and into the prompt, so after a compaction the only copy is whatever the summary kept. The
hidden check is the same, so a constraint lost in compaction shows up as a failed `constraint` line.

## Gateways such as Claude Burst

A gateway between Claude Code and Anthropic changes what a run measures. [Claude Burst](https://github.com/andrewbakercloudscale/claude-burst)
sits in that path. Its pauseless compaction shortens what is sent past a threshold (300k by default, off until
enabled), and its failover can answer with another model when a limit runs out.

Burst installs in one of two modes. Transparent mode redirects `api.anthropic.com` machine-wide through
`/etc/hosts`, so eval sandboxes go through it too. Base-url mode sets `ANTHROPIC_BASE_URL` to `127.0.0.1:7777` in
`~/.claude/settings.json`. Eval sandboxes read it too, even though each has its own config folder: on 2026-12-13
(Claude Code 2.1.345) a `bugfix-pagination` run's requests appeared in `~/.config/claude-burst/metrics.jsonl`, with
`ANTHROPIC_BASE_URL` in the runner's environment and without it. In either mode, use `burst-off` or
`--require-direct` for a run that is compared against a baseline taken without Burst.

- Before each run, the runner asks Burst's local API (`127.0.0.1:7788`) whether it is running and at what
  threshold it compacts, reads which mode it was installed in, and notes any `ANTHROPIC_BASE_URL` in the
  runner's own environment. It prints a warning for each, and records them under `gateway` in `results.json`.
- `--require-direct` refuses to start when either is in the path. Use it for any run compared against a
  baseline taken without one.
- Each run records `models`: calls per model that answered, subagents included. After a run, the runner lists
  any model other than `--model`. A subagent may pick its own model; a failover shows up here too.

## Companion plugins such as context-mode

`--companion PLUGIN_DIR` loads a second plugin beside the arm, to measure a plugin someone might install with
it. `claude plugin eval` loads one plugin per run, so the companion is copied into the staged arm under
`companions/<name>`. Its hooks and MCP servers join the arm's manifest, with `${CLAUDE_PLUGIN_ROOT}` paths moved
under that folder. Its references to its own tool names are renamed to the arm's prefix
(`mcp__plugin_<arm>_<server>__`). The run turns mocks off and allows those tools. Results go to
`<stamp>-<arm>+<name>`, and `results.json` records the companion's name, version and tools under `companion`.

- The companion's skills don't load.
- An arm that already declares hooks or MCP servers is refused, since merging them isn't supported.
- Its hooks and MCP servers share the sandbox's HOME, so state kept there is one store.

```sh
python3 evals/run_eval.py --arm superpoteto --companion ../upstream/context-mode/plugins/claude-code --tag short --runs 3 --max-cost-usd 15
```

The [context-mode results](../docs/superpoteto/context-mode-results.md) used this.

## Session cases through Claude Burst

Burst summarises older messages in the background and swaps the summary in only at a prompt the user types. A
`claude plugin eval` run sends one prompt, so Burst can never compact it. `run_session_eval.py` runs a
**session case** instead. That is a folder under `session-cases/` with `case.json` (`scaffold_from` names the
`cases/` case whose `scaffold.sh` and hidden `check.sh` it reuses, plus `timeout_seconds`) and `prompts/*.md`,
sent in file-name order into one session: `claude -p`, then `claude -p --resume`.

```sh
python3 evals/run_session_eval.py --arm superpoteto --case marathon-in-parts --runs 4 --concurrency 3 --max-cost-usd 45
python3 evals/run_session_eval.py --arm superpoteto --companion ../upstream/context-mode/plugins/claude-code \
  --case marathon-in-parts --runs 4 --concurrency 3 --max-cost-usd 45
```

- **Burst must be running.** Each run scaffolds into `~/.cache/superpoteto-evals/sessions/<stamp>/<label>-r<n>`.
  Burst treats sessions under a temp folder as having no repository. Through Burst's admin API, the runner sets
  that folder's Compact at to `--burst-compact-at` (default 100k) and removes the override when the run ends. Your
  other sessions keep their own thresholds.
- **Between prompts** the runner waits, up to `--summary-wait-seconds`, while Burst is still writing a summary
  for the session, as a person pausing would.
- **Your own config stays out, but not by sandbox.** Runs use `~/.claude` because Burst finds a session's
  repository from its transcript there, so transcripts land in `~/.claude/projects`. Settings load only from the
  project (`--setting-sources project`), so your hooks, RTK included, don't run. Your MCP servers and Claude Code's
  Artifacts server are denied by name. claude.ai connectors, CLAUDE.md files and auto memory are switched off
  by environment variables. Tools are allowed by name; permission checks are not bypassed.
- **A companion loads as itself**, with a second `--plugin-dir`, under its own name, the way an install does.
  Its MCP tools are allowed, and `CONTEXT_MODE_DATA_DIR` keeps context-mode's index beside the workspace.
- **Recorded per run** in `results/<stamp>-session-<label>/results.json`: the hidden check, each prompt's
  reported cost, turns, wall time and any wait, Burst's compaction events from its log, what Burst metered for
  the session (its own summary calls included), and peak context, calls and tool output from the transcript.
  A resumed session reports its running cost, so the session's cost is its last prompt's figure.
- `--max-cost-usd` stops new runs once reached; runs already going finish.

## Real sessions

`evals/sessions.py` reads Claude Code's own transcripts (`~/.claude/projects`) and reports each session's
main-thread calls, peak context, Claude Code compactions, cost (API-equivalent, from Claude Code's running
total) and two gateway signals:

- `drops`: falls in context of at least 50k tokens, to under half, with no compaction boundary. Claude Code's
  transcript records what was sent, so this is a gateway swapping in a summary. Across 408 sessions without a
  gateway there were none.
- `mismatch`: calls answered by another model than Claude Code requested.

```sh
python3 evals/sessions.py --since 2026-12-14
python3 evals/sessions.py --since 2026-11-15 --until 2026-12-13 --plugin pstack --json /tmp/pstack-sessions.json
```

Sessions are labelled by the poteto-mode command that started them (`superpoteto`, `pstack`, or `none`), and
ones with fewer than 20 calls are skipped, as are this repository's own eval runs. The output names your projects: keep it out of the repository.

## Baselines and comparisons

```sh
python3 evals/baseline.py promote evals/results/<run>/results.json [...] --out evals/baselines/<name>.json
python3 evals/baseline.py compare evals/baselines/pstack.json evals/baselines/superpoteto.json
python3 evals/baseline.py compare evals/baselines/pstack.json evals/baselines/superpoteto.json --floor evals/baselines/bare.json
```

`promote` merges the runs of one arm, for example its short and long suites. It keeps the pins (model,
Claude Code version, both commits) and the metrics, and drops everything that names a path on your machine.
Commit the files it writes to `evals/baselines/`.

`compare` takes baselines or raw `results.json` files. For each case it prints the pass count, the median
peak context and cost with their min and max, and arm b's change in peak context against arm a. Judge a
change by the medians across cases and by whether the ranges overlap, not by one case.

With `--floor`, it also prints each case's change in overhead: the peak context above the bare arm's median
peak. On short cases Claude Code alone is most of the peak, so this shows what a skill change did more
clearly than the raw peak. Per case it is noisy too: two identical arms differed by -44% to +105%. A case is
left out when the first arm adds less than 10% of the floor, as pstack does on the long and marathon cases:
a percentage of an overhead that small is only noise.

## What is measured

The metrics are read from each run's stream-json trace (`lib/metrics.py`). Only the main thread counts;
subagent calls are excluded.

- `peak_context`: the largest prompt the model saw, counting input, cache writes and cache reads. This is the
  number SuperPoteto exists to lower.
- `final_context`: the size of the prompt on the last call.
- `main_thread_calls`: the number of model calls on the main thread.
- `compactions`: how many times the conversation was compacted.
- `compaction_pre_tokens`: the context size each compaction started from.
- `context_before_first_edit`: the size of the prompt when the agent first edits a file with Edit, Write or
  NotebookEdit. For resume tasks, this shows what it cost to get back up to speed. Edits made through Bash are
  not counted.
- `tool_output_chars`: the characters of tool output, by tool. This shows where the context came from.
- `total_cost_usd`, `num_turns`, `billed_tokens`: cost, turns and tokens as Claude Code reported them.
- `check_passed`: whether the case's hidden `check.sh` passed.
- `subchecks`: counts of the `PASS:` and `FAIL:` lines that `check.sh` printed, with the names of the
  sub-checks that failed. Long and resume cases print one line per part and per decision, so partial work
  and forgotten decisions show up here.

The `blind` tag holds mid-sized cases written by agents that were told not to read the skills:
`blind-sibling-loyalty` (a fault reported in one place that lives in four), `blind-contract-fleet` (a drifted
field type against a "keep each field's type" constraint) and `blind-consumer-parcels` (an untested reader of
a changed reference format). They are small enough for Sonnet or an open model, at about $0.20 a run on
Sonnet. The first two separate the arms on Sonnet 5.5 and the first on GLM-5.3-Flash. The third is a guard.
See `docs/superpoteto/small-model-rules-results.md`.

`blind-readers-brewery` is a harder reader case: a batch code changes shape and five places read the old one
and fail without an error. It separates the arms on GLM-5.3-Flash and not on Sonnet 5.5. See
`docs/superpoteto/delegated-sweep-results.md`.

## Pass or fail

Each case's graders only catch obvious failures. Whether a run passed is decided by `cases/<case>/check.sh`:

- The runner runs it after the eval, on a copy of the run's workspace.
- The agent never sees it.
- It exits 0 only if the task was really done. For a bug fix, the hidden assertions must pass. For a rename, the
  old name must be gone everywhere and the behaviour unchanged. For a read-only investigation, nothing may change.

## Adding a case

Create `cases/<name>/` with these files:

- `prompt.md`: frontmatter plus the task. Start the task with `/superpoteto:poteto-mode`. The runner rewrites
  the prefix for each arm.
- `case.yaml`: `schema_version: "1.1"` and `context.scaffold_script: scaffold.sh`.
- `scaffold.sh`: builds the starting repo in the current folder. Commit it with a fixture identity.
- `check.sh`: the hidden check. Make both scripts executable.
- `graders/*.md`: at least one cheap grader.

Before adding a case, confirm that `check.sh` fails on the untouched scaffold and passes once the task is done.

## Tests

```sh
python3 -I -m unittest discover -s evals/tests -p 'test_*.py'
```
