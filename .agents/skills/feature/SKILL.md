---
name: feature
description: >-
  Starts a new feature, fix, or chore on a dedicated git branch off main,
  clarifies requirements with the user before coding, and follows TDD and
  artifact rebuild rules. Use when the user invokes `/feature <name>` or asks
  to start a new feature branch.
---

# Start a Feature Branch (`/feature <name>`)

Use this procedure whenever starting a new logical feature, bugfix, or chore in Myou.

## Steps

1. **Normalize the branch name:**
   - Convert `<name>` into a lowercase hyphenated slug (e.g., `playback speed` -> `playback-speed`).
   - Use `feat/<slug>` by default, or `fix/<slug>` / `chore/<slug>` when clearly a bugfix or maintenance task (or when explicitly specified).

2. **Check git state before branching:**
   - Run `git branch --show-current` and `git status -s`.
   - **If on `main` with a clean working tree:** create the branch immediately:
     ```bash
     git checkout -b <prefix>/<slug>
     ```
   - **If already on another feature branch or the working tree has uncommitted changes:** **stop and ask the user** whether to:
     - continue on the current branch,
     - commit/stash current work and branch off `main`, or
     - abort.

3. **Clarify requirements before writing any code or tests:**
   - If the user only gave a feature name (e.g., `/feature playback-speed`) or if any UX behavior, platform scope (Android phone vs. Google TV), API contract, error handling, or edge case is underspecified, **stop and ask concise clarifying questions** first (`ask_question` for design choices, short plain-text questions for quick factual details).
   - Never guess non-trivial requirements and bury assumptions in code.

4. **Implement & iterate on the branch:**
   - Follow `~/.gemini/config/skills/test-driven-development/SKILL.md` (Red -> Green -> Refactor).
   - Intermediate checkpoint commits on the feature branch are allowed without waiting for approval (note that `.git/hooks/pre-commit` runs affected tests on every commit, and `delivery_guard.py` protects test lines committed in `HEAD`).
   - Once tests pass, rebuild affected deployable artifacts so the user can test on real devices:
     - **Server (`server/lib/`, `server/bin/`):** atomic `.tmp` compile + `mv -f` + `systemctl --user restart myou-proxy` + verify `/health`.
     - **Client (`client/lib/`, `client/packages/.*/lib/`, `client/android/app/src/`):** `./client/build_android.sh --arm64 && ./client/build_android.sh --tv`.
   - **Do NOT merge to `main` yet.** Wait for the user to verify on device and run `/ship` (or explicitly say the feature is ready).
