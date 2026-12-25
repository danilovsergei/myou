# Project Context & Execution Rules

- Default branch: `main`
- SDKs: `flutter` and `dart` on `PATH` (or set `FLUTTER_ROOT`)
- Subprojects:
  - `packages/myou_protocol/`: Shared Dart protocol models & helpers (`packages/myou_protocol/lib/`, `packages/myou_protocol/test/`)
  - `client/`: Flutter Android phone & Google TV client (`client/lib/`, `client/packages/native_surface_view/lib/`, `client/test/`)
  - `server/`: Pure Dart `yt-dlp` proxy server (`server/bin/main.dart`, `server/lib/`, `server/test/`), default HTTP port `8090`

## Delivery & Verification

- **Single source of truth:** `.agents/delivery.json` drives the global Antigravity hook (`~/.gemini/config/hooks/delivery_guard.py`), `verify_all.sh`, `.githooks/pre-commit`, and `.githooks/pre-push`.
- **Verification commands:**
  - `./verify_all.sh` — runs all suites from `.agents/delivery.json` (`protocol`, `client`, and `server`: format, analyze, and tests).
  - `./verify_all.sh --suite <name>` — runs a single suite (`protocol`, `client`, or `server`).
  - `./verify_all.sh --live` — also checks the live proxy `/health` endpoint on `127.0.0.1:8090` (override with `MYOU_PORT`).
- **One-time setup after cloning:** `git config core.hooksPath .githooks`.
- **Protected high-risk paths** (configured in `.agents/delivery.json`): `*.sql`, `migrations/`, keystores, `server/start_server.sh`, `client/download_mpv_v41.sh`, `.github/workflows/`.
- **Global workflow:** Branching, `/feature`, `/ship`, and push safety follow `~/.gemini/config/rules/git-workflow.md` and the global `/feature` and `/ship` skills (also avoid staging `myou_icons.html` or `client/android/key.properties`).

## Mandatory Post-Change Artifact Rebuilds (Component-Scoped)

Whenever production code changes in a component (after tests pass, unless the user explicitly says to skip builds), rebuild and publish that component's deployable artifact before concluding:

- **Server (`packages/myou_protocol/lib/`, `server/lib/`, `server/bin/`):**
  `dart compile exe server/bin/main.dart -o server/bin/myou-proxy-server.tmp && mv -f server/bin/myou-proxy-server.tmp server/bin/myou-proxy-server && systemctl --user restart myou-proxy` (and verify `/health`).
- **Client (`packages/myou_protocol/lib/`, `client/lib/`, `client/packages/.*/lib/`, `client/android/app/src/`):**
  `./client/build_android.sh --arm64 && ./client/build_android.sh --tv` so both phone (`bin/myou-arm64.apk`) and TV (`bin/myou-tv.apk`) OTA APKs and their `.version.json` sidecars are always published.
- Pure test/docs/CI/tooling edits do not require binary/APK rebuilds.
