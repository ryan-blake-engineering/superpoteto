# Syncing with upstream pstack

SuperPoteto started from the `pstack/` folder of [cursor/plugins](https://github.com/cursor/plugins). Its history was imported with `git subtree split`, so the original authors keep their commits.

`UPSTREAM` at the repository root holds the `cursor/plugins` commit that SuperPoteto last synced from. Every sync starts from it, so the compare shows only upstream's changes, not your own edits mixed in.

## Steps

Run these from the SuperPoteto repository root. The upstream clone is expected at `../upstream/cursor-plugins`.

1. See what upstream changed since the last sync:

   ```bash
   U=../upstream/cursor-plugins
   git -C "$U" pull
   git -C "$U" log --oneline "$(cat UPSTREAM)"..HEAD -- pstack/
   git -C "$U" diff "$(cat UPSTREAM)"..HEAD -- pstack/
   ```

2. Port the changes you want. Upstream paths drop their `pstack/` prefix here.
3. Rebuild the Claude Code tree:

   ```bash
   node scripts/generate-harness.mjs
   ```

4. Run the evals against both upstream pstack and SuperPoteto, and compare.
5. Record the new sync point and commit it with the ported changes:

   ```bash
   git -C "$U" rev-parse HEAD > UPSTREAM
   ```

## Fallback

If porting by hand gets tedious, `git subtree split --prefix=pstack` in the upstream clone produces pstack's history again. Repeat runs build on earlier ones, so the new commits can be merged here.
