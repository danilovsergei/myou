# Project Context & Execution Rules

- Working Directory: `/home/geonix/Build/myou`
- SDK Paths:
  - Flutter: `/home/geonix/Build/flutter/bin/flutter`
  - Dart: `/home/geonix/Build/flutter/bin/dart`
- Subprojects:
  - `client/`: Flutter Android phone & Google TV client (`client/lib/`, `client/packages/native_surface_view/lib/`, `client/test/`)
  - `server/`: Pure Dart `yt-dlp` proxy server (`server/bin/main.dart`, `server/lib/`, `server/test/`), default HTTP port `8090`

## Mandatory Testing & Zero-Regression Pipeline

Every code change in this repository is governed by global Antigravity lifecycle hooks (`~/.gemini/config/hooks.json` -> `~/.gemini/config/hooks/delivery_guard.py`), `.agents/delivery.json`, and local git hooks:

1. **Mandatory Test Coverage & Auto-Run (`Stop` hook):** Whenever production or test files change, affected subproject test suites (`client` / `server`) run automatically, per-subproject test coverage is enforced, and stale binaries/APKs or stray cache files trigger a reminder (unless `@skip-test-gate` is explicitly included by the user).
2. **Permission Gate on Existing Tests & High-Risk Paths (`PreToolUse` `force_ask`):** Extending committed test files by appending new `test(...)` / `testWidgets(...)` blocks is allowed without prompting. Modifying or deleting existing committed test lines, running destructive commands, or editing protected paths (`*.sql`, `migrations/`, keystores, `server/start_server.sh`, `client/download_mpv_v41.sh`, `.github/workflows/`) triggers an interactive confirmation prompt (`force_ask`). Note: committed-test diff protection (`HEAD` comparison) activates once an initial git commit exists.
3. **Instant Static Feedback (`PostToolUse` hook):** Every `.dart`, `.sh`, and `.json` edit is checked immediately (`dart analyze`, `bash -n`, `json.loads`).
4. **Independent Code & Architecture Review Gate:** Substantive changes (`>= 2` production files or `>= 30` changed production lines) require an independent read-only `research` subagent review using `~/.gemini/config/skills/code-architecture-review/SKILL.md` before concluding (unless `@skip-review` is included).
5. **Red-Green Verification:** New bugfix/feature test cases must fail before the fix/feature and pass afterwards. Run `./verify_all.sh` (or `./verify_all.sh --live` to also verify the running server `/health` endpoint on `127.0.0.1:8090`) for full local verification.
6. **Mandatory Post-Change Artifact Rebuilds (Component-Scoped):** Whenever production code changes in a component (after tests pass, unless the user explicitly says to skip builds), rebuild that component's deployable artifact before concluding:
   - **Server (`server/lib/`, `server/bin/`):** `/home/geonix/Build/flutter/bin/dart compile exe server/bin/main.dart -o server/bin/myou-proxy-server` (or restart `./server/start_server.sh`).
   - **Client (`client/lib/`, `client/packages/.*/lib/`):** `cd client && /home/geonix/Build/flutter/bin/flutter build apk --release` (`client/build/app/outputs/flutter-apk/app-release.apk`).
   - Pure test/docs/CI-only edits do not require binary rebuilds.

### Structured Delivery Workflow
- **Bug fixes:** Strictly follow `reproduce -> write failing test (Red) -> fix -> verify (Green)`. Never mask HTTP/runtime errors behind generic UI messages.
- **Multi-file features:** Use `/plan` or `/grill-me` upfront to settle design and acceptance tests before editing, and `/boost` when deeper verification is desired.
