---
name: ship
description: >-
  Verifies, reviews, and squash-merges the current feature branch into main as
  a single clean Conventional Commit, then deletes the merged branch. Use only
  when the user explicitly invokes `/ship` or confirms a feature is ready to
  merge into main.
---

# Ship a Feature to `main` (`/ship`)

Only run this procedure after the user explicitly confirms the feature is ready.

## Steps

1. **Validate branch and working tree hygiene:**
   - Run `git branch --show-current` and `git status -s`.
   - **If on `main`:** stop and ask the user what should be committed instead of blindly committing directly on `main`.
   - Check for scratch/untracked junk (e.g., `*.tmp`, preview `*.html`); never stage those.
   - Commit any remaining legitimate edits for the feature on the current branch so the working tree is clean before merging.

2. **Verify tests, artifacts, and architecture review against `main..HEAD`:**
   - Run `./verify_all.sh --live` (or `./verify_all.sh` if `myou-proxy` is intentionally stopped).
   - Confirm affected deployable artifacts are fresh for changes in `main..HEAD`:
     - **Server (`server/lib/`, `server/bin/`):** atomic `.tmp` compile + `mv -f` + `systemctl --user restart myou-proxy` + verify `/health`.
     - **Client (`client/lib/`, `client/packages/.*/lib/`, `client/android/app/src/`):** `./client/build_android.sh --arm64 && ./client/build_android.sh --tv`.
   - Run an independent read-only `research` subagent review (`~/.gemini/config/skills/code-architecture-review/SKILL.md`) against the full `main..HEAD` diff if not already approved at current `HEAD`. Fix any Critical/Important issues and re-verify before merging.

3. **Squash-merge into `main` as one Conventional Commit:**
   - Chain with `&&` so the feature branch is deleted **only** after the squash commit succeeds:
     ```bash
     git checkout main && git merge --squash <branch> && git commit -m "<type>(<scope>): <summary>" && git branch -D <branch>
     ```
   - Never run `git push` unless explicitly requested by the user.

4. **Report completion:**
   - Share the new commit hash, summary message, and confirm `git status -s` is clean on `main`.
