# Myou Proxy Server

Pure Dart HTTP streaming proxy (`:8090`) and UDP LAN discovery server (`:8091`) backing the Myou Android phone and Google TV client.

## Architecture Overview

- **Cookieless playback (`/api/resolve/<videoId>`, `/stream/<videoId>`, `/hls/...`):** Extracts streams without cookies so YouTube returns the full set of video/audio formats (falling back to browser cookies only if cookieless extraction fails, e.g., bot check / sign-in).
- **Authenticated recommendations (`/api/recommendations`):** Uses your configured browser cookies (default: `chrome`) so the feed reflects your YouTube account.
- **Decoupled watch-progress reporting (`POST /api/watch-progress/<videoId>`):** Accepts lightweight best-effort progress updates from the phone/TV player, replies immediately with `202 Accepted`, and asynchronously sends authenticated `GET` pings to YouTube's `playbackTracking` endpoints (`s.youtube.com/api/stats/playback` and `s.youtube.com/api/stats/watchtime`) using your browser cookies. Active tracking sessions live strictly in server RAM (no local `watched.json` persistence); YouTube remains the single source of truth.
- **Other endpoints:** `/health`, `/api/search`, `/api/channel/<id>/videos`, `/api/logs`, `/api/updates/latest`, `/download/<apk>`.

## Project-Owned Nightly `yt-dlp`

Rather than depending on a system-wide or user-global `yt-dlp` installation (which frequently lags behind YouTube extractor changes), Myou manages its own isolated nightly Python zipapp at **`server/bin/yt-dlp`** (gitignored).

### Binary Resolution Order

Both `ProcessYtDlpRunner` and `ProcessWatchSessionExtractor` share `ProcessYtDlpRunner.resolveDefaultYtDlpPath(...)`:

1. Explicit `ytdlpOverride` (if provided)
2. `<dir-of-myou-proxy-server>/yt-dlp` (i.e. `server/bin/yt-dlp`)
3. `<cwd>/bin/yt-dlp` and `<cwd>/server/bin/yt-dlp`
4. Fallback: `$HOME/bin/yt-dlp`, `$HOME/.local/bin/yt-dlp`, `/usr/local/bin/yt-dlp`, `/usr/bin/yt-dlp`

`ProcessWatchSessionExtractor` also passes the resolved zipapp path directly into its embedded Python helper and prepends it to `sys.path`, ensuring watch-progress reporting uses the exact same `yt_dlp` version as recommendations and playback (no pip install required).

### Updating `yt-dlp` (`server/update_ytdlp.sh`)

`./server/update_ytdlp.sh` checks the latest official nightly zipapp directly from GitHub (`https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download`) and safely swaps it in place:

1. Downloads only `SHA2-256SUMS` (~1 KB) first and extracts the expected 64-hex SHA-256 for `yt-dlp`.
2. Compares against the existing `server/bin/yt-dlp` checksum and exits early if already up to date — **without downloading the ~3 MB binary**.
3. When missing or outdated, downloads the `yt-dlp` zipapp into a temporary directory alongside the target and verifies its SHA-256 **before** executing it.
4. Smoke-tests the zipapp:
   - Confirms `--version` succeeds and prints a version.
   - Confirms `yt_dlp` loads from inside the downloaded zipapp itself (not a system install) and exposes `YoutubeIE._mark_watched`.
5. Atomically replaces `server/bin/yt-dlp` via `mv -f` (same-filesystem rename). Because `myou-proxy-server` resolves and spawns `yt-dlp` per request, updates take effect immediately **without restarting the proxy**.

Run manually anytime:

```bash
./server/update_ytdlp.sh
./server/bin/yt-dlp --version
```

Options:
- `--target <path>` — destination path (default: `server/bin/yt-dlp`)
- `--base-url <url>` — release base URL (default: GitHub `yt-dlp-nightly-builds` latest)

## Systemd User Service Infrastructure

Portable systemd user unit templates live in `server/systemd/`:

| Template | Deployed Unit (default) | Purpose |
| --- | --- | --- |
| `myou-proxy.service.template` | `myou-proxy.service` | Runs `server/start_server.sh` (`Type=simple`, `Restart=always`, `RestartSec=5`, journal logging) |
| `myou-ytdlp-update.service.template` | `myou-proxy-ytdlp-update.service` | `Type=oneshot` unit invoking `server/update_ytdlp.sh` |
| `myou-ytdlp-update.timer.template` | `myou-proxy-ytdlp-update.timer` | Hourly schedule (`OnCalendar=hourly`, `RandomizedDelaySec=5m`, `Persistent=true`) |

### Install / Reinstall

```bash
./server/install_systemd_service.sh
```

What the installer does:
1. Validates all inputs (decimal ports `1..65535`, safe token names, non-empty target directory).
2. Renders all three templates cleanly (disables bash `patsub_replacement`, quotes `ExecStart`, escapes `%` as `%%` for systemd) and installs them atomically (`chmod 0644`, `EXIT` trap cleanup) into `~/.config/systemd/user/` (or `$XDG_CONFIG_HOME/systemd/user/`).
3. Bootstraps `server/bin/yt-dlp` via `update_ytdlp.sh` if it does not exist yet.
4. Runs `systemctl --user daemon-reload`, enables and restarts `myou-proxy.service`, and enables/starts `myou-proxy-ytdlp-update.timer`.

Options:
- `--port <port>` — HTTP proxy port (default: `8090`)
- `--udp-port <port>` — UDP discovery port (default: `8091`)
- `--browser <name>` — browser for YouTube cookies (default: `chrome`)
- `--service-name <name>` — systemd unit base name (default: `myou-proxy`)
- `--target-dir <dir>` — unit destination directory (default: `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user`)
- `--no-start` — render and write unit files only; skip bootstrap and `systemctl` calls
- `--skip-ytdlp-download` — skip bootstrapping `server/bin/yt-dlp` if missing

### Day-to-Day Operations

```bash
# Proxy service
systemctl --user status myou-proxy
systemctl --user restart myou-proxy
journalctl --user -u myou-proxy -f

# Nightly yt-dlp updater & timer
systemctl --user list-timers myou-proxy-ytdlp-update.timer
systemctl --user start myou-proxy-ytdlp-update.service   # trigger update now
journalctl --user -u myou-proxy-ytdlp-update -n 50

# Health check
curl -sS http://127.0.0.1:8090/health
```

> **Note:** After rebuilding `server/bin/myou-proxy-server`, restart the service with `systemctl --user restart myou-proxy`. When compiling while the service is running, write to a temp file and `mv -f` to avoid `ETXTBSY` (`Text file busy`).

## Running Manually & Testing

```bash
# Build & run directly in foreground
./server/start_server.sh

# Server unit tests (including updater, resolver, zipapp import, and systemd installer tests)
cd server && /home/geonix/Build/flutter/bin/dart test

# Full repo verification (client + server + live /health check on :8090)
./verify_all.sh --live
```
