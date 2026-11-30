---
name: sync-upstream
description: "Use when the user asks to sync/update this fork with upstream mem0ai/mem0, fetch the latest upstream main, or merge upstream's main into the current branch. Examples: \"sync with upstream\", \"merge in the latest mem0 main\", \"pull in upstream changes\", \"update from mem0ai/mem0\"."
---

# Sync with upstream mem0ai/mem0

Merge the latest `main` from the upstream `mem0ai/mem0` repo into the current branch. This repo is a
fork/derivative with substantial local changes (auth, projects, MCP server, dashboard), so upstream
merges routinely hit real, semantically meaningful conflicts — not just noise. Treat every conflict as
a small design decision, not a mechanical pick of "ours" or "theirs".

Merge (not rebase) is the default here because `main` tracks a shared remote (`ai-memory/main`) —
merging doesn't rewrite existing history, so no force-push is ever required to publish the result.

## 0. Safety checks first

- `git status` — if there are uncommitted changes, stop and ask the user to commit or stash (`git stash -u`)
  before merging. Never merge over dirty state.
- Note the current branch name and commit count (`git log --oneline -1`, `git rev-list --count HEAD`) so
  you can sanity-check the merge commit landed cleanly afterward.

## 1. Ensure the upstream remote exists

```bash
git remote -v
```

If no remote points at `mem0ai/mem0`, add it (name it `upstream`):

```bash
git remote add upstream https://github.com/mem0ai/mem0.git
```

If a remote already exists under a different name, just use that name in the steps below instead of
adding a duplicate.

## 2. Fetch the latest upstream state

```bash
git fetch upstream
```

This will print a long list of new/updated branches and tags — that's normal for an active repo, not a
problem.

## 3. Merge upstream/main

```bash
git merge upstream/main --no-edit
```

The merge will stop with **exit code 1** either when it's cleanly finished (rare) or, far more
commonly, on real conflicts. After the merge invocation:

```bash
git status
```

- If it says `Unmerged paths`, go to step 4.
- If it says `Already up to date.` or the merge committed cleanly, go to step 6.

**Working-directory gotcha:** don't `cd` into a subdirectory mid-merge and then run `git add <path>` with
a path relative to the repo root — it will fail with "pathspec did not match". Stay at the repo root for
all `git add` calls, or use paths relative to wherever you actually are.

## 4. Resolve each conflicted file

List conflicts and locate markers:

```bash
git status --short | grep ^UU
grep -n "^<<<<<<<\|^=======\|^>>>>>>>\|^|||||||" <file>
```

If conflicts don't show the merge-base section, enable diff3 style for clearer three-way context:

```bash
git config merge.conflictStyle diff3
```

With diff3 style (`<<<<<<< HEAD` / `||||||| merge base` / `=======` / `>>>>>>> upstream/main`), you get
the merge-base content in addition to both sides — use it to tell whether a hunk is a genuine rewrite of
the same logic (reconcile both intents) or one side just moved/reformatted code the other side didn't
touch (usually keep the side with the real behavioral change and drop the stale duplicate).

For each conflict, read enough surrounding context (not just the marked hunk) to understand *why* each
side changed the code, then resolve by intent rather than by side:

- **Both sides fix the same bug differently** — prefer whichever fix is more correct/complete (e.g. a
  conditional that only applies to the actually-affected models beats a blanket "always true"), but keep
  any part of the other side that adds real value (e.g. a new dependency it introduced).
- **Both sides add different, unrelated features in the same spot** (e.g. one adds a JWT-authenticated
  Streamable-HTTP endpoint, the other adds a JWT-authenticated SSE endpoint) — keep both, don't pick one.
- **A later upstream commit reverts/changes a decision from an earlier one** — check whether upstream's
  own history already converged on one approach (a later commit removing what an earlier commit added)
  and follow that trajectory instead of re-introducing the abandoned approach.
- **Add/add conflicts on a whole new file** (both sides independently added the same filename) — diff the
  two versions; if they're near-identical, keep the one consistent with decisions already made elsewhere
  in this merge (e.g. matching endpoint URLs chosen for a related conflict) and drop the other.
- **Import/dependency conflicts** — if the merged function bodies below end up referencing names from
  both import styles (e.g. `uuid` vs `uuid as uuid_mod`), don't rewrite the already-merged bodies; just
  import under both names to satisfy every call site with minimal risk.
- **Role/permission checks added by a later local commit** (e.g. introducing a "writer" role) — after
  resolving the direct conflict, grep the file for the old pattern (e.g. `!= "owner"`) to see if sibling
  endpoints the merge auto-resolved already moved to the new pattern, and bring any conflict-adjacent
  checks you hand-resolved into line for consistency.

After editing a file, verify it's actually clean before moving on:

```bash
grep -n "^<<<<<<<\|^=======\|^>>>>>>>\|^|||||||" <file>   # exit 1 (no output) = clean
```

For Python files touched, a quick syntax sanity check is cheap and catches botched merges immediately:

```bash
python3 -m py_compile <file>
```

## 5. Stage and complete the merge

```bash
git add <resolved-file-1> <resolved-file-2> ...
git status --short | grep ^UU   # confirm no unmerged paths remain
GIT_EDITOR=true git commit --no-edit
```

Unlike a rebase, this is a **single merge commit** — there's no per-commit `--continue` loop. Once every
conflicted file is staged, one commit finishes the whole merge.

## 6. Final verification

Once the merge commit exists (`git log --oneline -1` shows a merge commit, or `git status` said
`Already up to date.`):

```bash
# Repo-wide marker sweep (excludes noise dirs)
grep -rl "^<<<<<<<\|^=======\|^>>>>>>>\|^|||||||" --include="*.py" --include="*.ts" --include="*.tsx" \
  --include="*.txt" --include="*.md" . 2>/dev/null | grep -v -E "node_modules|\.omo/"

# Spot-check syntax on any Python files you hand-resolved
python3 -m py_compile <touched files>

git log --oneline -15
git status --short
```

Report to the user:
- Which upstream ref was merged (`upstream/main` at commit X)
- How many conflicts were hit and a one-line summary of each resolution
- That nothing was pushed yet, and that — because this was a merge, not a rebase — publishing it is a
  normal (non-force) push, but still requires explicit user confirmation per the git safety rules.

Do not run `git push` as part of this skill. If the user wants the merged branch published, confirm
explicitly before pushing.
