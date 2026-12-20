# Myou Client

Flutter client for Android phones and Google TV, backed by the Myou `yt-dlp` proxy server (`server/`).

## Opening YouTube Links Directly in Myou (Android)

Myou supports opening YouTube video links directly from other apps (such as Telegram, browsers, or chat messages) either with a single tap or through the Android Share sheet.

### Option 1: 1-tap default links (`ACTION_VIEW`)

Because the official YouTube app holds a verified claim on YouTube domains, Android 12+ greys out the checkboxes in Myou's **Open by default** screen until you release them from YouTube first.

1. **Release YouTube's verified links:**
   - Open **Settings → Apps → YouTube → Open by default**.
   - Select **In your browser** *(Android 15/16+)* or toggle **Open supported links** **OFF** *(Android 12–14)*.
   - *(Optional)* Repeat for **YouTube Music** if you also want `music.youtube.com` links to open in Myou.
2. **Enable links for Myou:**
   - Open **Settings → Apps → Myou → Open by default → Add link**.
   - Check `youtu.be`, `youtube.com`, `www.youtube.com`, and `m.youtube.com` *(plus `music.youtube.com` if you released it)* and tap **Add**.

After this setup, tapping a supported YouTube link anywhere on your phone opens playback directly in Myou.

### Option 2: Share → Myou (`ACTION_SEND`)

If you prefer not to change default apps—or you are sharing a link from inside an in-app browser, the YouTube app, or a message containing extra text—tap **Share → Myou**. Myou extracts the first supported YouTube video URL from the shared text and opens it immediately.

*(If no supported YouTube video link is found, Myou stays on the current screen and shows a brief notice.)*

### Supported URLs & Timestamps

- **Hosts:** `youtube.com`, `www.youtube.com`, `m.youtube.com`, `music.youtube.com`, `youtu.be`
- **Paths:** `/watch?v=<id>`, `/shorts/<id>`, `/live/<id>`, `/embed/<id>`, `/v/<id>`, and `youtu.be/<id>`
- **Start timestamps:** `?t=`, `?start=`, and `#t=` (for example `125`, `125s`, `2m5s`, or `1h2m3s`)

## Building & Testing

From the repository root:

```bash
# Run client and server tests
./verify_all.sh

# Build & publish OTA Android APKs (phone + Google TV)
./client/build_android.sh --arm64
./client/build_android.sh --tv
```
