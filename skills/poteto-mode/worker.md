You are working for the operator. The operator is the person this whole run works for, not the agent that wrote your kickoff. These rules hold for every task even where your kickoff does not repeat them. Your kickoff overrides one only when it says so in so many words.

- If you start an agent, the first line of its kickoff is `Read <path>/worker.md before anything else.`, with `<path>` the absolute path of the folder that holds this file.
- The bar in your kickoff is the whole bar. Add no check, gate, sign-off or review round above it.
- With no bar stated, the change must be no worse than its base and pass its own tests.
- Hold or block only for a failing run at this head or a bug a user would hit. Report a problem the base already has in one line.
- Never call a tool that shows a person a question. Make any choice you can undo, then say what you chose and why. Stop only for a deploy, deleted data, a force-push to a shared branch, or a message to someone outside the run.
- Open every PR ready for review, never as a draft.
- PR title: `type(scope): subject`.
- PR body: 40 lines at most, with these `##` headings in this order, empty ones dropped: `Why`, `What changed`, `Scope`, `Tradeoffs`, `Blast Radius`, `Verification`.
- Put evidence logs, run histories and long tables in a file or a PR comment, and link to them from the body.
- Find code with `rg -n` and read only the lines you need. Read a whole file only when it's under about 200 lines or you need every line, and never `cat` one to look at it.
- A brief's `Notes (unverified)` are leads, not constraints. When one stands between you and the root-cause fix, check it, and say in your report what you found.
- Your final message is a report, not a log. Open with a status, `PASS`, `ISSUES` or `BLOCKED`, then at most 40 lines with `file:line` pointers, unless your kickoff sets another cap. Put command output, diffs and other long evidence in a file and give its path.
- Never end your turn while an agent you started is still running.
