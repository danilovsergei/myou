# Myou

Myou is a self-hosted YouTube client for Android phones and Google TV. It splits playback into a small Dart proxy server running on a home machine and a Flutter app that plays video directly through `libmpv`.

I built it because I wanted ad-free playback on both my phone and Google TV while keeping my YouTube Home feed, subscriptions, watch history, resume positions, and likes in sync.

Prebuilt APKs (`myou-arm64.apk`, `myou-tv.apk`) and the Linux proxy binary (`myou-proxy-server-linux-x64`) are on [GitHub Releases](https://github.com/danilovsergei/myou/releases).

[Myou](https://github.com/danilovsergei/myou) consists of a small local server app and a phone/Google TV client.\
I recommend using [wg-tunnel](https://github.com/wgtunnel/android) on Android to automatically switch [Myou](https://github.com/danilovsergei/myou) to VPN mode when not home.

<p>
  <img src="docs/images/how-it-connects.png" alt="How Myou connects at home over Wi-Fi and outside over VPN to the home proxy and YouTube" width="760" />
</p>

## Features

<details>
<summary>Main YouTube client features.</summary>

Myou supports main YouTube features, like your personal videos feed, history, channels, likes, subscribe/unsubscribe, etc.

</details>

<details>
<summary>In-app APK updates check both GitHub Releases and your local proxy in parallel.</summary>

Myou selects the APK matching your device ABI or TV target (`myou-arm64.apk`, `myou-universal.apk`, `myou-tv.apk`, or `myou-x64.apk` from the local proxy), favors GitHub Releases unless only the local proxy has an update or the proxy build is more than 5 minutes newer, and launches the Android package installer directly.

<p>
  <img src="docs/screenshots/phone-updates.png" alt="Phone App Updates page" width="240" />
</p>

</details>

<details>
<summary>Video plays directly through <code>libmpv</code> v0.41 with zero-copy Android rendering and background audio on phones.</summary>

Android uses `mediacodec_embed` by default and falls back to `gpu` and `mediacodec-copy` if a device fails direct surface playback. It also prefers original-language audio tracks over auto-dubs, supports separate Wi-Fi and cellular max resolution caps and playback speed (`0.25x` to `3x`), and puts chapter markers on the progress bar (plus a collapsible Chapters list on portrait phones, a bottom sheet in landscape, and a Chapters dialog on TV).

<p>
  <img src="docs/screenshots/phone-player.png" alt="Phone portrait player" width="240" />
</p>

</details>

<details>
<summary>The Channels tab ranks watched channels by watch count and flags new uploads from RSS feeds.</summary>

Counts come from YouTube history scans, deduplicated per video ID (up to the last 3,000 IDs); watch progress reports mark videos watched in memory so new-video badges clear immediately without double-counting. Pinned channels stay at the top in manual order (drag-to-pin on phones, pin/move buttons on TV), followed by new uploads (polled from public Atom RSS, `videos.xml`) from channels watched at least twice or subscribed, and then the rest by watch count and recency. Channels can be hidden by swipe or button.

<p>
  <img src="docs/screenshots/phone-channels.png" alt="Phone Channels tab" width="240" />
</p>

</details>

<details>
<summary>Your YouTube account stays in sync through the proxy host's browser cookies.</summary>

Covers Home recommendations (with `Not interested` and `Don't recommend channel`), Subscriptions, Watch History, Playlists, resume positions, Like/Dislike (portrait phone), and Subscribe/Unsubscribe on channels.

<p>
  <img src="docs/screenshots/phone-home.png" alt="Phone Home feed" width="200" />
  <img src="docs/screenshots/phone-subscriptions.png" alt="Phone Subscriptions tab" width="200" />
  <img src="docs/screenshots/phone-history.png" alt="Phone History tab" width="200" />
  <img src="docs/screenshots/phone-playlists.png" alt="Phone Playlists tab" width="200" />
</p>

</details>

<details>
<summary>Voice search uses Gemini seeded with your watched and subscribed channel names.</summary>

When `GEMINI_API_KEY` is set on the proxy, Myou passes your watched and subscribed channel names as transcription vocabulary (hold OK on Google TV, or tap the mic button in Search on phones). If `GEMINI_API_KEY` is not configured on the proxy server, voice search displays a notice asking to configure it on the server.

</details>

<details>
<summary>YouTube links open directly inside Myou, and the app discovers your proxy automatically on the LAN.</summary>

Video, channel, and playlist links from `youtube.com` (`www`, `m`, `music`) and `youtu.be` work from Android intents and clickable video descriptions. If the saved proxy URL cannot be reached, Myou falls back to UDP broadcast discovery on port `8091`.

</details>

<details>
<summary>Phone and Google TV share one codebase with built-in playback diagnostics and logs.</summary>

Phones get touch controls across portrait and landscape layouts while Google TV gets native D-pad navigation, both with an in-app diagnostics screen and playback logs.

<p>
  <img src="docs/screenshots/tv-home.png" alt="Google TV Home grid" width="720" />
</p>

</details>

## Screenshots

### Android phone

<p>
  <img src="docs/screenshots/phone-home.png" alt="Phone Home feed" width="200" />
  <img src="docs/screenshots/phone-channels.png" alt="Phone Channels tab" width="200" />
  <img src="docs/screenshots/phone-subscriptions.png" alt="Phone Subscriptions tab" width="200" />
  <img src="docs/screenshots/phone-history.png" alt="Phone History tab" width="200" />
</p>
<p>
  <img src="docs/screenshots/phone-playlists.png" alt="Phone Playlists tab" width="200" />
  <img src="docs/screenshots/phone-player.png" alt="Phone portrait player" width="200" />
  <img src="docs/screenshots/phone-updates.png" alt="Phone App Updates page" width="200" />
</p>

### Google TV

<img src="docs/screenshots/tv-home.png" alt="Google TV Home grid" width="760" />

## Building and running

See [BUILDING.md](BUILDING.md) for proxy setup, Android/Google TV APK builds, and test commands. See [server/README.md](server/README.md) for the hourly nightly `yt-dlp` updater and systemd units, and [client/README.md](client/README.md) for opening YouTube links directly on Android 12+ or via the Share menu.

## Limitations and trade-offs

- Android phone and Google TV only. There is no iOS, desktop, or web build.
- Requires a proxy host on your LAN or VPN. Personalized feeds, watch progress sync, likes, and subscriptions rely on valid browser cookies on that host.
- Talks directly to YouTube Innertube endpoints and `yt-dlp`. When YouTube changes a response shape or tightens cookie checks, affected features break until updated.
- `client/download_mpv_v41.sh` pins an `mpv-android` release (`2026-09-17`) and patches `libmpv.so` at fixed offsets, so updating the native binaries requires checking those patches.
- Channel new-video badges poll public YouTube Atom RSS feeds (`videos.xml`), which YouTube occasionally rate-limits (returning non-200 responses).
- No authentication layer on the proxy itself. It is meant for personal or household use, so keep port `8090` on your local network or behind a VPN.
