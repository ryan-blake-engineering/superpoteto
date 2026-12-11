---
name: no-comments
description: "Spawn Comment Sicko, fix accepted findings, and offer encodings for claimed constraints."
disable-model-invocation: true
---

# No comments

**In Claude Code.** pstack skills use Cursor names. Map them as you go:

- `Task` → `Agent`. `generalPurpose` → `general-purpose`. `readonly: true` → `Explore`, and the brief says "do not edit files". `poteto-agent` and `comment-sicko` → `superpoteto:poteto-agent` and `superpoteto:comment-sicko`.
- A `claude-<family>-<version>-<effort>[-fast]` slug → `model: "<family>"` and `effort: "<effort>"`. Any other slug, `auto`, or `inherit-parent` → omit `model`. Pass both on every `poteto-agent` spawn.
- `run_in_background: false` → pass it, since Claude Code otherwise runs subagents in the background.
- The todolist tool → `TodoWrite`, or a list in your reply. `AskQuestion` → `AskUserQuestion`, or plain text in `-p` mode.
- Another pstack skill → `Read` `../<name>/SKILL.md` from this file and follow it. `~/.cursor/` → `~/.claude/`.
- A step that needs Cursor Automations, Bugbot setup, or a Cursor cloud agent → write `Skipped in Claude Code: <step>.` and go on.

Read [the full adapter](../../docs/harness/claude-code.md) only for a Cursor name not mapped here.

Spawn Comment Sicko. Act on accepted findings.

Defer to Comment Sicko's fresh perspective.

## Scope

Use the caller's files or diff. Otherwise use the current diff against the base branch, default `main`, including the working tree.

## Steps

1. Spawn `Task` with `subagent_type: "comment-sicko"`. Pass the scope. Pick each subagent's reasoning level for the job, per the Subagents section of the **poteto-mode** skill. Do not restate its rules.
2. Inspect its report and diff. Reject application-code edits, scope escapes, exception-protected deletions, misstated `MUST KILL` reasons, and flags that treat kept intentional code as guilty. Reshape flags on our-code surprises stay actionable. Do not restore those comments. A keep survives only with proof it is about something we cannot change. Audit missed scoped lint and TypeScript suppressions. Correctness or safety suppressions stay actionable `MUST KILL`s. Restore deletions only with exact exceptions and scoped proof. Before accepting thin `IMPORTANT` or `do not remove` kills or keeps, trace their symbol or run `/why` on it. If a kill is ambiguous, do not restore. If a keep is refuted or still ambiguous, delete it. Revert and rerun one rejected report with the failure named. Reject a second, report it open, and fail `/no-comments`.
3. Fix trivial accepted flags directly by deleting a dead path, dropping a parameter, or using the real API. If any fix needs a shape, run `/architect` once for the accepted set and surrounding code. Stop at the sketch. Architect shapes. Step 4 implements.
4. Implement the smallest root-cause fix in scope. Remove every named workaround. If the root cause is out of scope, land the smallest in-scope fix and report the rest open. The **principle-fix-root-causes** and **principle-redesign-from-first-principles** skills guide intent only. Neither authorizes widening the fence nor fixing instances outside it. Never bolt on symptom guards.
5. Constraint comments say `do not remove`, `do not change wording`, or `talk to X before changing`. Leave keeps about things we cannot change. Offer the cheapest in-scope type, runtime, test, or CI lint. Wait for interactive approval. Unattended and eval require caller pre-approval. If approved, encode then delete. Otherwise delete, report the constraint open, and sketch out-of-scope work.
6. Report the deletion count, restored comments, reruns, architect sketch, fixes, encoding offers, encodings, unenforced constraints, and other open work.
