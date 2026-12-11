# SuperPoteto harness tree

This folder is generated from `skills`, `agents`, `docs/guide`, `docs/harness/claude-code.md`, `README.md`, `LICENSE`, and `plugin.json`. Do not edit it by hand.

Cursor uses the repository root directly, and Claude Code installs `claude-code/`. The tree leaves out the rest of the repository, such as `automations` and `assets`. A relative link to a file that the tree leaves out points at that file on GitHub `main` instead.

After editing those sources, run `node scripts/generate-harness.mjs` from the repository root and commit the result.
