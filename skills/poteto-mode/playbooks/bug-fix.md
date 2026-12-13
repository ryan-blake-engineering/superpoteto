### Bug fix

**You own this task. Plan, review, verify.** Delegate large investigations and fixes to subagents, stay in the lead. Pick each subagent's reasoning level for the job, per the Subagents section.

Be scientific. Every shipped line traces to runtime evidence. Belt-and-suspenders that "might help" is a hypothesis, not a fix. It does not ship. When evidence refutes a hypothesis, revert what it motivated. The smallest change the evidence justifies ships, nothing more.

1. Reproduce it yourself on the surface where it was reported, even when a debug protocol says to ask the user. Ask the user only with a specific reason you cannot reach that surface, after driving it as far as it goes. If it won't reproduce directly, synthesize the trigger, tighten conditions, or instrument until it fires.
2. Binary-search the cause. Form the candidate hypotheses, then rule them out until one survives. Seed them with a trace of the affected subsystem and the **why** skill for regression history. Each pass, take the split that cuts the most remaining problem space, get runtime evidence, eliminate. When program state is unclear, add instrumentation or logging and read it as the code runs. Don't guess. Confirm the surviving *mechanism* with runtime evidence before step 4's `architect` or an `interrogate` fan-out.
3. Sweep for the pattern. The report names where someone noticed the fault, not every place it lives. Search for every other place that computes or decides the same thing, by what the code does rather than by the names in the report: every place that derives a total, parses an ID, or applies a rule. List each with `file:line`, then fix it or say why it's safe.
4. Plan the fix. If it crosses a function boundary, `architect` first. A fix of a few edits, make yourself. A larger one, delegate to a subagent using your configured bug-fix model (default `claude-opus-5-5-xhigh-fast`) with a specific scope.
5. Verify on the same surface. Check each place from step 3, not only the reported one. The original repro now passes. "Inconclusive" or wrong-surface is not a pass. Flag it. Unit tests show branch behavior, not bug absence.
6. Stage the commits so the failing repro lands before the fix in git history. See the **tdd** skill for the failing-test-first cadence when the bug has a cheap local test path. Skip it when the test would be expensive, integration-heavy, or unclear.
   This is the canonical **sequence-verifiable-units** principle skill, the failing test first and the fix on top.
7. Run **Opening a PR**.

**Reply:** what was broken, root cause, fix, how you verified. Paste failing-then-passing repro output verbatim.
