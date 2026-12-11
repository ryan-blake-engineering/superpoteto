---
name: architect
description: "Sketch types, signatures, and module structure before code, then stay in the loop while implementation fills in. Use for /architect, 'architect this', 'design this', or non-trivial work where jumping to code would lock in the wrong shape."
disable-model-invocation: true
---

# Architect

**In Claude Code.** pstack skills use Cursor names. Map them as you go:

- `Task` → `Agent`. `generalPurpose` → `general-purpose`. `readonly: true` → `Explore`, and the brief says "do not edit files". `poteto-agent` and `comment-sicko` → `superpoteto:poteto-agent` and `superpoteto:comment-sicko`.
- A `claude-<family>-<version>-<effort>[-fast]` slug → `model: "<family>"` and `effort: "<effort>"`. Any other slug, `auto`, or `inherit-parent` → omit `model`. Pass both on every `poteto-agent` spawn.
- `run_in_background: false` → pass it, since Claude Code otherwise runs subagents in the background.
- The todolist tool → `TodoWrite`, or a list in your reply. `AskQuestion` → `AskUserQuestion`, or plain text in `-p` mode.
- Another pstack skill → `Read` `../<name>/SKILL.md` from this file and follow it. `~/.cursor/` → `~/.claude/`.
- A step that needs Cursor Automations, Bugbot setup, or a Cursor cloud agent → write `Skipped in Claude Code: <step>.` and go on.

Read [the full adapter](../../docs/harness/claude-code.md) only for a Cursor name not mapped here.

Before writing code, trace every system the change touches, then sketch two different shapes for it (types, signatures, module boundaries) and pick the one where each piece of state has one owner, each task has one way to do it, and callers need to know least. Redesign instead of patching if workarounds repeat.

For a large or contested design, run the **arena** skill instead of sketching alone.
