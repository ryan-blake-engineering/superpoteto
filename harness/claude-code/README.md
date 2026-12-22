<p align="center"><img src="./assets/logo.png" alt="SuperPoteto mascot" width="160"></p>

# SuperPoteto

pstack's rigor at a fraction of the context, proven by evals.

SuperPoteto is a fork of [pstack](https://github.com/cursor/plugins/tree/main/pstack), the engineering skills by [poteto](https://x.com/poteto). It keeps pstack's playbooks, skills and principles, and changes how `poteto-mode` spends context so long sessions stay small. Every change is measured against upstream pstack with the [evals](https://github.com/ryan-blake-engineering/superpoteto/blob/main/evals/README.md) in this repository, and a change stays only if the evals show it helps.

> [!NOTE]
> SuperPoteto is an independent project. It is not affiliated with, endorsed by or supported by poteto, Cursor or the pstack maintainers. Report SuperPoteto problems in [this repository's issues](https://github.com/ryan-blake-engineering/superpoteto/issues), not upstream.

SuperPoteto targets Claude Code. The repository still carries pstack's Cursor manifest, but the evals don't cover Cursor.

## Results so far

Measured against pstack 0.15.51 with Claude Code 2.1.345 and `claude-opus-5-5`:

| Tasks | pstack | SuperPoteto |
| --- | --- | --- |
| Hard gauntlet: one three-part session with four hidden traps, 12 runs | 6/12 pass, $2.51 | 12/12 pass, $2.44 |
| 10 short tasks, 3 runs each | 30/30 pass, $0.36 a run | 30/30 pass, $0.30 a run |
| Trap, long and held-out guards | all pass | all pass |

- **More rigor on the hard case.** pstack's misses were all one trap: a bug report names two places, and the
  same fault lives in two more. SuperPoteto sweeps for every place that computes the same thing before it
  fixes a reported bug (p = 0.007).
- **Cheaper everyday tasks.** Small changes are made in the main chat instead of a subagent, so short tasks
  cost 17% less than pstack's.
- **The rigor gain rests on one case so far.** Two held-out cases in new domains didn't trip pstack, so they
  can't confirm it generalises. SuperPoteto matched pstack on both.

Full tables, method and caveats: [hard cases](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/hard-cases-results.md),
[held-out cases](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/held-out-results.md), [Phase 2](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/phase-2-results.md), and
the earlier [Phase 0](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/phase-0-baseline.md), [Phase 1](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/phase-1-results.md)
and [Phase 3](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/phase-3-results.md) reports. The
[context-mode trial](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/context-mode-results.md) found that plugin not worth adding beside
SuperPoteto: 66/69 against 69/69, at 6% more cost.

On smaller models the gap is wider on trap cases. On Sonnet 5.5 SuperPoteto passed the hard gauntlet 6 of 12
times and pstack 0 of 12. On the open model GLM-5.3-Flash it passed 27 of 30 trap-case runs and pstack 19 of
30. Long and held-out cases were level on Sonnet
([smaller-model results](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/smaller-model-results.md)).

Two rules added after those results took the Sonnet 5.5 gauntlet to 12 of 12. On two new cases written without
sight of the rules, SuperPoteto passed 22 of 24 runs on Sonnet and pstack 6 of 24
([rules and blind cases](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/small-model-rules-results.md)).

Handing a second sweep to a fresh subagent took GLM-5.3-Flash on the hard gauntlet from 2 of 12 to 8 of 12, where
pstack and no plugin passed 0 of 6 each. On the five trap cases it passed 30 of 30 and pstack 19 of 30
([second sweep and reader case](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/delegated-sweep-results.md)).

On Sonnet 5.6 both pass the hard gauntlet, SuperPoteto 12 of 12 times and pstack 11 of 12. SuperPoteto costs 40%
less a run ($1.43 against $2.36), and 64% less on a smaller case
([second sweep on the session's model](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/session-model-sweep-results.md)).

## What's different from pstack

- **A pattern sweep before every bug fix.** The report names where someone noticed the fault, not every place
  it lives, so `poteto-mode` finds every other place that computes or decides the same thing and fixes or
  clears each one.
- **A reader sweep before changing a value's shape.** When a change alters an identifier's format, a field's
  type or a file layout, `poteto-mode` finds every place that reads it, including scripts and code without
  tests.
- **Constraint conflicts are settled from the repo.** When a constraint seems to forbid the root-cause fix,
  `poteto-mode` checks the docs, the write path and the changelog, restores the documented behaviour and
  reports it, rather than handing the decision back.
- **A fix named in a report is treated as a guess.** The symptom is the requirement. If the named fix would
  block behaviour the contract permits, `poteto-mode` fixes the root cause and says why.
- **A second sweep by a fresh agent.** In a session that holds more than one task, a read-only subagent gets
  the fault or the changed value, without the main agent's list of sites, and reports every place it finds.
  It runs on the session's own model.
- **Small changes stay in the main chat.** Only changes larger than a few edits go to a subagent.
- **A context budget.** `poteto-mode` searches with `rg -n` and reads only the lines it needs. It sends long
  command output to a file and reads the tail, and it reviews diffs by `--stat` first.
- **Briefs quote constraints.** A subagent's brief quotes the user's constraints word for word. The main
  chat's own reading of the code goes under `Notes (unverified)`, which the subagent may overturn.
- **Delegated reading.** Reading more than about 3 files or 300 lines goes to a read-only subagent, which
  reports at most 40 lines with `file:line` pointers.
- **Foreground subagents.** Subagents run with `run_in_background: false`, and the agent never ends its turn
  while one is still running. In a headless run (`claude -p`, CI), a background subagent still running 10
  minutes after the final turn is stopped and its work is dropped.
- **Capped worker reports.** A worker opens with PASS, ISSUES or BLOCKED, then reports at most 40 lines.
- **Built for Claude Code.** Cursor-only triggers are gone from `poteto-mode`, and each skill carries a short
  Cursor-to-Claude Code name map, so sessions don't read the full adapter doc.

## Install

In Claude Code:

```bash
/plugin marketplace add ryan-blake-engineering/superpoteto
/plugin install superpoteto@superpoteto
```

Claude Code doesn't update third-party plugins by default. To get each change on `main`, turn on auto-update for `superpoteto` under `/plugin` → **Marketplaces**. To update by hand, run this in a shell and start a new session:

```bash
claude plugin marketplace update superpoteto
claude plugin update superpoteto@superpoteto
```

Install SuperPoteto or pstack, not both. Both ship `poteto-mode` and `poteto-agent`, so with both installed an agent can load pstack's copy instead.

Claude Code prefixes plugin commands, so `/poteto-mode` is `/superpoteto:poteto-mode`. The [Claude Code adapter](./docs/harness/claude-code.md) maps the other Cursor names that skills use. A step that needs a Cursor-only feature, such as Bugbot or Cursor Automations, is skipped with a one-line note.

Claude Code installs a generated copy of the plugin from [`harness/claude-code/`](https://github.com/ryan-blake-engineering/superpoteto/tree/main/harness/claude-code). After you change a skill, run `node scripts/generate-harness.mjs` from the repository root and commit the result.

## Get started

1. Run [`/superpoteto:setup-pstack`](./skills/setup-pstack/SKILL.md). Pick a reasoning budget and the models for each role. It writes `~/.claude/rules/pstack-models.md`.
2. Start any task that needs rigor with [`/superpoteto:poteto-mode`](./skills/poteto-mode/SKILL.md).

```
/superpoteto:poteto-mode this pr has a subtle bug where the scroll drifts every 750ms even when idle. repro first, then fix and verify.
```

New to pstack? The [guide](./docs/guide/README.md) walks through a first real task. Unsure which skill fits? Ask [`/superpoteto:poteto-help`](./skills/poteto-help/SKILL.md).

## How poteto-mode works

`poteto-mode` reads your request and matches it to a playbook. It opens a todo list from the playbook's steps and runs the other skills as the steps need them. The full rules are in [`skills/poteto-mode/SKILL.md`](./skills/poteto-mode/SKILL.md).

<details>
<summary>The 22 playbooks</summary>

| playbook | for |
|---|---|
| [investigation](./skills/poteto-mode/playbooks/investigation.md) | a read-only question. how does x work, why was y built this way, are we sure. |
| [bug fix](./skills/poteto-mode/playbooks/bug-fix.md) | reproduce a defect, root-cause it, and fix with runtime evidence. |
| [perf](./skills/poteto-mode/playbooks/perf-issue.md) | trace a measured slowness and improve it against a baseline. |
| [hillclimb](./skills/poteto-mode/playbooks/hillclimb.md) | sustained, scientific improvement of one metric against a target, looping hypotheses with before/after measurement and one commit per accepted win. |
| [runtime forensics](./skills/poteto-mode/playbooks/runtime-forensics.md) | diagnose a live symptom (leak, idle-cpu spin, glitch) from instrumentation. |
| [trace forensics](./skills/poteto-mode/playbooks/trace-forensics.md) | diagnose a captured profiling artifact (cpuprofile, trace, spindump, heap snapshot). |
| [feature](./skills/poteto-mode/playbooks/feature.md) | new or changed behavior, built from a named data shape. |
| [refactoring](./skills/poteto-mode/playbooks/refactoring.md) | a behavior-preserving change to structure or shape. |
| [prototype](./skills/poteto-mode/playbooks/prototype.md) | a throwaway sketch to make a design or behavioral decision cheaply, or to settle an empirical fork by observing it. |
| [visual parity](./skills/poteto-mode/playbooks/visual-parity.md) | pixel-exact ui equivalence between two implementations. |
| [authoring a skill](./skills/poteto-mode/playbooks/authoring-a-skill.md) | writing or editing a SKILL.md. |
| [eval](./skills/poteto-mode/playbooks/eval.md) | test how a skill or prompt change affects agent behavior, blinded. |
| [babysit](./skills/poteto-mode/playbooks/babysit.md) | drive a pr or a stack to merge-ready: conflicts, review threads, ci. |
| [shipping](./skills/poteto-mode/playbooks/shipping.md) | independently verify a green stack, then land the contiguous verified run bottom-up through github by default or origin when available. |
| [autonomous run](./skills/poteto-mode/playbooks/autonomous-run.md) | drive a long task to completion without stopping. |
| [autopilot-full](./skills/poteto-mode/playbooks/autopilot-full.md) | run independent prs to merged with one owner per pr. a swarm verifies each code-ready head, and every later change to the patch gets a fresh check. |
| [autopilot-stack](./skills/poteto-mode/playbooks/autopilot-stack.md) | autopilot-full without the merge. build and verify prs for the operator to review and land, stacking a pr only on a pr it builds on. |
| [session pickup](./skills/poteto-mode/playbooks/session-pickup.md) | resume or take over a prior agent's in-flight work. |
| [pause safely](./skills/poteto-mode/playbooks/pause-safely.md) | suspend in-flight work cleanly so it can be resumed later. |
| [multi-phase plan](./skills/poteto-mode/playbooks/multi-phase-plan.md) | work that spans phases or stacked PRs. |
| [worktree cleanup](./skills/poteto-mode/playbooks/worktree-cleanup.md) | reclaim disk by pruning merged or abandoned worktrees and stale ios simulators, safety-gated. |
| [opening a pr](./skills/poteto-mode/playbooks/opening-a-pr.md) | open a ready pr from small ordered commits with a conventional commits title and a briefing-style body. invoked at the end of every other playbook. |

</details>

## Skills

`poteto-mode` runs most of these for you. Use one directly when you want just that step, for example `/superpoteto:interrogate review this pr.`

<details>
<summary>All skills</summary>

| skill | use it when |
|---|---|
| [`/poteto-mode`](./skills/poteto-mode/SKILL.md) | default entry point for any non-trivial task. |
| [`/poteto-help`](./skills/poteto-help/SKILL.md) | you're new to pstack, or unsure which skill, playbook, or principle fits. finds out what you're trying to do, answers that part, and hands you a prompt to type. runs only when you type `/poteto-help`. |
| [`/in-your-own-words`](./skills/in-your-own-words/SKILL.md) | you want the agent to play back your goal and the problem before it starts. runs only when you type `/in-your-own-words`. |
| [`/sharpen`](./skills/sharpen/SKILL.md) | you want a prompt made deeper, not bigger, before you send it: what a top professional would do that you didn't ask for, the raw material they'd start from, their methods and tools, and an outside check that the result is right. hands back the rewritten prompt, which asks the agent to prototype any choice an experiment can settle and leaves product and preference choices to you. doesn't do the task. runs only when you type `/sharpen`. |
| [`/reframe`](./skills/reframe/SKILL.md) | you can't name what you're building, so you can't ask an agent for it clearly. starts from your files and your own words. if they could describe more than one problem, it lists the two or three it could be, with the sign that tells each apart, and picks the likeliest. then it gives 8 to 12 expert terms ranked by how much they'd change what you build, each tied to the part of your description it names and to a real project whose link it checked. borrows terms from 2 or 3 neighboring fields that solved the same problem under other names, says where each analogy breaks, then rewrites your description with the new words. runs only when you type `/reframe`. |
| [`/how`](./skills/how/SKILL.md) | you want a walkthrough of how a subsystem works. |
| [`/why`](./skills/why/SKILL.md) | you want to know why something was built this way. answers from the record, not the code: the commits and pr discussions that introduced it and each later change, and other sources when that trail is thin. cites what the authors wrote, marks its own inferences, and says what the record does not answer. |
| [`/recall`](./skills/recall/SKILL.md) | you're starting or resuming work and want your recent context on a topic rebuilt from your own chat history and the shared record, handed back as a tight current-state brief. |
| [`/ketchup`](./skills/ketchup/SKILL.md) | you want what changed in this chat since your last message, in plain words and small visuals, with every item waiting on you listed and decidable from the reply alone, even when that makes the reply long. |
| [`/ketchup-video`](./skills/ketchup-video/SKILL.md) | you want the `/ketchup` catch-up as a short subtitled video of slides, with the calls waiting on you as text under it. |
| [`/blast-radius`](./skills/blast-radius/SKILL.md) | you have a small-looking change and want to know what else it could break, with the one fact it's safe because of proven by running code, not asserted. |
| [`/architect`](./skills/architect/SKILL.md) | you're about to write code that crosses a function boundary and want the caller's usage, types, and module shape settled first. |
| [`/arena`](./skills/arena/SKILL.md) | you want N parallel attempts at the same thing, then to grab the best parts of each. |
| [`/swarm`](./skills/swarm/SKILL.md) | you want N parallel workers across different slices or races, then one aggregated report. |
| [`/interrogate`](./skills/interrogate/SKILL.md) | you have a diff and want different models to try to break it, keeping only findings a run proves. |
| [`/automate-me`](./skills/automate-me/SKILL.md) | you want your own `-mode` skill, drafted from how you've actually worked. |
| [`/make-bot-ui`](./skills/make-bot-ui/SKILL.md) | you want a page or dashboard whose buttons wake a Grok Bot over a webhook, including the sender-key handoff and Tailscale. |
| [`/setup-pstack`](./skills/setup-pstack/SKILL.md) | you want to pick which models pstack uses per role. detects your models and writes a config rule. |
| [`/reflect`](./skills/reflect/SKILL.md) | a long task landed and you want the recipe captured as a skill edit. |
| [`/correct`](./skills/correct/SKILL.md) | you keep correcting agents for the same mistakes. mines history for mistake classes, fixes each at the highest level that works (architecture, then types, lint, and ci, then tests, with docs last), and keeps a table pairing each rule with what enforces it. |
| [`/no-prose`](./skills/no-prose/SKILL.md) | you want to cut agent-facing markdown bloat. inventories docs, rules, and skills, replaces enforceable claims with code, types, lints, or tests, deletes dead prose, and drops surviving text that fails blinded ablation. |
| [`/teach`](./skills/teach/SKILL.md) | you want to actually understand a change or subsystem, not just have it summarized. runs how + why and weaves one plain explanation, built up diagram by diagram. |
| [`/tdd`](./skills/tdd/SKILL.md) | you're fixing a bug and there's a cheap local test path. write the failing test first, then the fix. |
| [`/benchmark-checklist`](./skills/benchmark-checklist/SKILL.md) | you ran a benchmark or measured a speedup or regression. vets the number (limiter, tuning, errors, repeat runs, end-to-end relevance) before you report or act on it. |
| [`/no-comments`](./skills/no-comments/SKILL.md) | strip comments before review; spawns Comment Sicko, fixes accepted findings, offers encodings for claimed constraints. |
| [`/typescript-best-practices`](./skills/typescript-best-practices/SKILL.md) | you're reading or editing typescript. grounds the type-system-discipline principle in syntax. |
| [`/figure-it-out`](./skills/figure-it-out/SKILL.md) | no bundled playbook fits. designs a rigorous, auditable playbook for the task. |
| [`/show-me-your-work`](./skills/show-me-your-work/SKILL.md) | you want a reviewable decision trail. logs decisions to a tsv you can commit. |
| [`/create-verification-skill`](./skills/create-verification-skill/SKILL.md) | your project has no scripted way to prove app behavior. generates a project-local verify skill with a feature map, for any language or platform. |
| [`/maintain-verification-skill`](./skills/maintain-verification-skill/SKILL.md) | your verify skill's feature map has drifted from the app. source wave + one live pass, at most one PR of proven corrections. |
| [`/create-formal-verification-skill`](./skills/create-formal-verification-skill/SKILL.md) | tests can't reach the case that breaks a race, retry, state machine, parser, or unsafe code. verifies one property with the tool that fits and generates a project-local skill to recheck it on every change. |
| [`/maintain-formal-verification-skill`](./skills/maintain-formal-verification-skill/SKILL.md) | code your formal verification covers has changed since it was last checked. updates the model, harness, or properties to match the code, reruns, and says whether each failure is drift in the verification or a bug in the code. |
| [`/statechart`](./skills/statechart/SKILL.md) | someone who owns the behavior or proof needs to see it, not read a spec. checks a tla+ model or a lean 4 proof, draws it as mermaid, marks each rule break or unproven gap, and gives the shortest path to each one. |
| [`/unslop`](./skills/unslop/SKILL.md) | you're cleaning up writing. removes AI tells. |
| [`/bro`](./skills/bro/SKILL.md) | you want the last message restated in plain human language, no jargon. |
| [`/technical-writing`](./skills/technical-writing/SKILL.md) | layered doc standard (Diátaxis + Google developer style + STE + Global English) for docs, RFCs, readmes, PR descriptions, commit messages. |

</details>

## Subagents

`poteto-mode` runs in the chat that receives it. That chat owns the playbook, the todo list and every subagent it starts.

- [`poteto-agent`](./agents/poteto-agent.md) is the wrapper for delegates. It reads `poteto-mode` in full before any work. Don't use it to run the playbook itself.
- [Comment Sicko](./agents/comment-sicko.md) is a read-only comment reviewer. Run it through [`/superpoteto:no-comments`](./skills/no-comments/SKILL.md).

## Principles

24 short skills, one principle each. `poteto-mode` indexes them inline, and other skills refer to them by name.

<details>
<summary>All 24 principles</summary>

| principle | group | rule |
|---|---|---|
| [laziness-protocol](./skills/principle-laziness-protocol/SKILL.md) | core | Bias toward deletion and the smallest change that solves the problem. |
| [foundational-thinking](./skills/principle-foundational-thinking/SKILL.md) | core | Apply before writing logic: choosing core types and data structures, sequencing scaffold-vs-feature work, asking what concurrent actors share. Get the data structures right so downstream code becomes obvious. |
| [redesign-from-first-principles](./skills/principle-redesign-from-first-principles/SKILL.md) | core | Redesign as if the requirement had been a foundational assumption from day one, instead of bolting it on. |
| [attack-the-premise](./skills/principle-attack-the-premise/SKILL.md) | core | Apply when two or more fixes that share one premise have failed the same gate. Write the premise down and test it directly before you write another fix that assumes it. |
| [subtract-before-you-add](./skills/principle-subtract-before-you-add/SKILL.md) | core | Remove dead weight, redundant validators, and stub references first, then build on the simpler base. |
| [minimize-reader-load](./skills/principle-minimize-reader-load/SKILL.md) | core | Count layers between question and answer, and hidden state in the reader's head; collapse one-caller wrappers and shrink mutable scope. |
| [outcome-oriented-execution](./skills/principle-outcome-oriented-execution/SKILL.md) | core | Apply during planned rewrites and migrations with explicit phase boundaries. Converge on the target architecture; don't preserve smooth intermediate states with throwaway compatibility code. |
| [experience-first](./skills/principle-experience-first/SKILL.md) | core | Choose user delight over implementation convenience; ship fewer polished features over more rough ones. |
| [exhaust-the-design-space](./skills/principle-exhaust-the-design-space/SKILL.md) | core | Build 2-3 competing prototypes and compare side by side before committing. |
| [build-the-lever](./skills/principle-build-the-lever/SKILL.md) | core | Apply to any non-trivial work, not just bulk work: edits, migrations, analyses, checks. Build the tool that does it or proves it (codemod, script, generator, or a skill your subagents follow) instead of working by hand. The tool is the artifact a reviewer can rerun. |
| [model-the-domain](./skills/principle-model-the-domain/SKILL.md) | architecture | Encode the domain in a structure instead of scattered conditionals. |
| [boundary-discipline](./skills/principle-boundary-discipline/SKILL.md) | architecture | Concentrate guards at system boundaries (CLI, config, network, external APIs); trust internal types and keep business logic in pure functions. |
| [type-system-discipline](./skills/principle-type-system-discipline/SKILL.md) | architecture | Make illegal states unrepresentable, brand semantic primitives, parse external data at boundaries, exhaust variants, derive from authoritative schemas. |
| [make-operations-idempotent](./skills/principle-make-operations-idempotent/SKILL.md) | architecture | Converge to the same end state regardless of partial prior runs. |
| [migrate-callers-then-delete-legacy-apis](./skills/principle-migrate-callers-then-delete-legacy-apis/SKILL.md) | architecture | Migrate callers and delete the old API in the same wave instead of preserving compatibility layers. |
| [separate-before-serializing-shared-state](./skills/principle-separate-before-serializing-shared-state/SKILL.md) | architecture | Eliminate the sharing first; serialize structurally only when one shared writer is a real invariant. |
| [prove-it-works](./skills/principle-prove-it-works/SKILL.md) | verification | Apply after completing a task, before declaring done. Verify against the real artifact (run the feature, read the actual value, inspect the diff), not a proxy, self-report, or 'it compiles.'. |
| [fix-root-causes](./skills/principle-fix-root-causes/SKILL.md) | verification | Trace each symptom back to the first place the system went wrong and fix it there. A guard is a fix only when the state it handles is legitimate. |
| [sequence-verifiable-units](./skills/principle-sequence-verifiable-units/SKILL.md) | verification | Apply to multi-step work (sweeps, migrations, runs of similar edits) and to how you stack commits and PRs. Break work into small units that each end in a verifiable state, check each before the next, and order delivery so the sequence proves itself to a reviewer. |
| [test-behavior-not-implementation](./skills/principle-test-behavior-not-implementation/SKILL.md) | verification | Apply when you write, change, or keep a test. Assert what the code's users can observe, so the test fails when that behavior breaks and keeps passing when only the internals change. |
| [explain-the-number](./skills/principle-explain-the-number/SKILL.md) | verification | Apply before you trust, report, or act on a number you measured: a speedup, a regression, a throughput, a latency, or an eval result. Find what limits it, and rule out that it measured something other than the work you think. |
| [guard-the-context-window](./skills/principle-guard-the-context-window/SKILL.md) | delegation | Route bulk to subagents; keep summaries in the main thread, not raw payloads. |
| [never-block-on-the-human](./skills/principle-never-block-on-the-human/SKILL.md) | delegation | Proceed, present the result, let the human course-correct after the fact; reserve confirmation for irreversible actions. |
| [encode-lessons-in-structure](./skills/principle-encode-lessons-in-structure/SKILL.md) | meta | Encode the rule as a lint, metadata flag, runtime check, or script instead of more text. |

</details>

## Not included

- `/deslop`, `control-cli` and `control-ui` ship in pstack's companion `cursor-team-kit` plugin, which SuperPoteto doesn't include.
- The [benny automation pack](https://github.com/ryan-blake-engineering/superpoteto/tree/main/automations/benny) runs on Cursor Automations, so it doesn't work in Claude Code.

## Staying in sync with pstack

[`UPSTREAM`](https://github.com/ryan-blake-engineering/superpoteto/blob/main/UPSTREAM) holds the `cursor/plugins` commit that SuperPoteto last synced from. Upstream changes are ported by hand and the evals are rerun after each sync. The steps are in [`docs/superpoteto/upstream-sync.md`](https://github.com/ryan-blake-engineering/superpoteto/blob/main/docs/superpoteto/upstream-sync.md).

## Credits and license

pstack is by [poteto](https://x.com/poteto) and its contributors. SuperPoteto's history starts from pstack's, so their commits keep their authors. MIT, see [LICENSE](./LICENSE).
