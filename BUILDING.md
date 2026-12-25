# Building and Running Myou

Instructions for running the Dart proxy server (`server/`), building the Android phone and Google TV apps (`client/`), and running the test suites.

## Proxy server (`server/`)

Requirements on the proxy host:

- Dart SDK `>=3.5.0 <4.0.0` (only needed to compile from source)
- `yt-dlp` (the server prefers `server/bin/yt-dlp`, fetched by `./server/update_ytdlp.sh`) plus `deno` if needed by your `yt-dlp` setup
- Chrome (or another browser passed to `--browser`) signed into YouTube for authenticated feeds and account actions

Start from the repo root (compiles `server/bin/myou-proxy-server` automatically when missing or outdated):

```bash
./server/start_server.sh
```

Or run the compiled binary directly (for a release download, use `myou-proxy-server-linux-x64`):

```bash
./server/bin/myou-proxy-server \
  --port 8090 \
  --udp-port 8091 \
  --browser chrome \
  --limit 30
```

Environment variables:

- `GEMINI_API_KEY`: enables `/api/transcribe` for voice search. Leave it unset to keep voice transcription disabled.
- `GEMINI_TRANSCRIBE_MODEL`: overrides the default model (`gemini-transcribe-1`).

Channel stats (watch counts, hidden channels, pinned order) are saved to `$XDG_DATA_HOME/myou/channel_stats.json` (or `~/.local/share/myou/channel_stats.json`). Recent server logs are exposed at `/api/logs`. See [server/README.md](server/README.md) for the hourly updater for nightly `yt-dlp` and systemd user unit installer.

Check `/health` to verify the proxy is up:

```bash
curl http://127.0.0.1:8090/health
```

## Android phone and Google TV apps (`client/`)

Building from source requires Flutter (CI builds with `3.50.3`), Java 17, and `python3`. The build script fetches `libmpv` v0.41 native libraries on the first run:

```bash
./client/build_android.sh --arm64
./client/build_android.sh --tv
```

Outputs land in `bin/myou-arm64.apk` and `bin/myou-tv.apk`, alongside `.myou-arm64.apk.version.json` and `.myou-tv.apk.version.json` for the in-app updater. Extra flags: `--universal`, `--x64`, `--debug`, and `--install` (`adb install -r`).

If none of the release signing values (`client/android/key.properties` or `ANDROID_KEYSTORE_*`) are configured, Gradle falls back to debug signing (which affects in-place OTA upgrades if the signing key changes later). Partial signing config or a missing keystore file fails the build with a `GradleException`.

On launch, if `/health` fails for the saved or default proxy URL (`http://127.0.0.1:8090`), Myou broadcasts a UDP discovery ping to port `8091` on the local subnet. Broadcasts do not cross routed VPNs (such as WireGuard), so enter the proxy URL manually in Settings when connecting remotely or on another subnet.

For opening YouTube links directly (`ACTION_VIEW`, which needs the Android 12+ **Open by default** steps) or via `Share -> Myou` (`ACTION_SEND`, which works without changing defaults), see [client/README.md](client/README.md).

## Tests

Portable commands using `flutter` and `dart` on `PATH`:

```bash
cd packages/myou_protocol && dart test
cd client && flutter test
cd server && dart test
```

`./verify_all.sh` runs all three suites (`protocol`, `client`, `server` — format, analyze, and tests) from `.agents/delivery.json` using `flutter`/`dart` on `PATH` (or `FLUTTER_ROOT`). Pass `--suite <name>` for one suite, or `--live` to also check `http://127.0.0.1:8090/health` after tests pass (override the port with `MYOU_PORT`).
