<p align="center"><img src="docs/images/icon.png" width="112" alt="Tandem icon"></p>

<h1 align="center">Tandem</h1>

<p align="center"><b>Phone Link for your Mac and your Android phone.</b><br>
Texts, calls, notifications, photos, clipboard and files from your phone, in one native Mac app.<br>
End-to-end encrypted, over your Wi-Fi or anywhere through a relay.</p>

<p align="center">
  <a href="../../releases/latest"><b>Download</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#what-it-does">Features</a> ·
  <a href="#privacy-and-security">Privacy</a> ·
  <a href="#build-from-source">Build</a>
</p>

<p align="center"><img src="docs/images/mac-messages-light.png" alt="Tandem on the Mac: messages" width="900"></p>

Windows has Phone Link and iPhones have Continuity. Android phones on a Mac have had a handful of separate tools. Tandem is one app: a native SwiftUI Mac app plus a small Kotlin companion on the phone. It was built for a Galaxy Z Fold, and it works on any phone running Android 13 or newer.

## What it does

| | |
|---|---|
| **Messages** | SMS and MMS threads with contact names and photos. Picture messages. Reply from the Mac keyboard, sent from your own number. RCS chats from Google Messages or Samsung Messages show up too, and replies go back as RCS |
| **Calls** | Incoming-call banner with Answer and Decline. Hang up, dial from the Mac or from any contact, mute, call history |
| **Notifications** | Live on the Mac as native banners and a feed. Reply inline, run notification actions, dismiss on the phone, mute noisy apps |
| **Photos** | Recent photos and videos with live thumbnails. New shots appear within seconds. Open, save, drag to Finder, delete (you confirm on the phone). Optional auto-import to `~/Pictures/Tandem` |
| **Clipboard** | Copy on the Mac and it's on the phone. Phone to Mac takes one tap: quick-settings tile, notification button or share sheet |
| **Files** | Drop files on the Mac window and they land in `Download/Tandem` on the phone. Share from any phone app to the Mac's Downloads. Browse the phone's storage from the Mac |
| **Phone status** | Battery, charging, signal, network, ringer and Do Not Disturb, in the sidebar and the menu bar |
| **Find my phone** | Rings at full volume even on silent, with a lock-screen Stop button |
| **Links** | Share a link on the phone and it opens in the Mac's browser |

<p align="center">
  <img src="docs/images/mac-notifications-dark.png" width="440" alt="Notifications, dark mode">
  <img src="docs/images/mac-photos-light.png" width="440" alt="Photos">
</p>
<p align="center">
  <img src="docs/images/mac-call-light.png" width="440" alt="Incoming call">
  <img src="docs/images/android-unfolded-light.png" width="300" alt="Phone app on a Galaxy Z Fold">
</p>

## Install

You need a Mac on **macOS 15 or newer** (Apple silicon) and a phone on **Android 13 or newer**.

### 1. The Mac app

1. Download **`Tandem-<version>-mac.zip`** from the [latest release](../../releases/latest) and unzip it.
2. Drag **Tandem.app** into **Applications**.
3. The app is not notarized by Apple, so macOS blocks the first launch. Do one of these:
   - right-click **Tandem.app** → **Open** → **Open**, or
   - run this once:
     ```bash
     xattr -dr com.apple.quarantine /Applications/Tandem.app
     ```
4. Open it. Allow **local network** access (so it can talk to your phone directly) and **notifications** (for Mac banners). If you missed the notification prompt, turn it on in System Settings → Notifications → Tandem.

### 2. The phone app

Get the APK on the phone with one of these:

- **From the Mac app (easiest):** on the pairing screen, click **Get the Android app** and scan that QR code with the phone's camera. The phone must be on the same Wi-Fi as the Mac.
- **From the release page:** open the [latest release](../../releases/latest) on the phone and download **`Tandem-<version>.apk`**.
- **Over adb**, which skips step 3 below:
  ```bash
  adb install Tandem-1.0.0.apk
  ```

Then:

1. Open the APK and allow your browser or file manager to install apps when Android asks.
2. Open Tandem once.
3. **Allow restricted settings.** Android 13+ blocks notification and SMS access for apps installed from a browser. Go to **Settings → Apps → Tandem → ⋮ (top right) → Allow restricted settings**. Not needed if you installed over adb.

### 3. Pair

1. On the Mac, Tandem shows a QR code.
2. On the phone, tap **Scan the code**, then **Pair**.
3. Go through **Finish setup** on the phone and allow each row. On Samsung phones, **Stay connected** matters most: it turns off battery optimisation, without which One UI kills background apps.

That's it. The phone reconnects by itself after reboots, network changes and updates.

### Updating

Download the new release and replace the app on each side. Pairing is kept.

**Upgrading from a self-built debug APK:** a release APK is signed with a different key, so Android refuses the upgrade. Uninstall the old one first, then pair again.

## Privacy and security

- **Pairing:** the QR code carries a fresh 32-byte secret. Nothing else is shared. There are no accounts and no server that knows who you are.
- **Encryption:** every message between the phone and the Mac is encrypted with ChaCha20-Poly1305, using session keys derived with HKDF from that secret and fresh nonces on both sides. A tampered, replayed or reordered frame ends the session.
- **Connection:** on the same Wi-Fi the two talk directly over a WebSocket. Anywhere else they meet on a relay, a Cloudflare Worker that forwards encrypted frames between the two. The relay sees a random room id and the timing and size of frames. It never sees names, numbers or content.
- **Pairing protection:** the phone always asks before pairing. Replacing a Mac that is already paired also asks for the phone's lock, so a stray link can't hand your phone to someone else's Mac.
- **Phone storage:** the secret on the phone is wrapped with an Android Keystore key and excluded from backups.
- **Clipboard:** copies from password managers (marked concealed or sensitive) are never sent.

The full protocol is in [protocol/PROTOCOL.md](protocol/PROTOCOL.md).

### About the default relay

Release builds use a public relay run by the author on Cloudflare's free tier. It only forwards ciphertext, but it is shared and can hit free-tier limits. To run your own:

```bash
cd relay && npm install && npx wrangler deploy
```

Then set its address in Tandem → Settings → General → **Relay**, and pair again.

## What it cannot do

These are Android rules, not missing work:

- **Call audio stays on the phone or its earbuds.** Android doesn't let apps capture or route call audio, and macOS can't act as a hands-free headset.
- **No in-call keypad or hold.** Android gives those only to the default phone app. Mute works. Speaker switching depends on the phone: some override it.
- **RCS shows only what arrives while Tandem runs.** There is no RCS API, so chats are rebuilt from notifications: no older history, and you can reply only while their latest message is still in the phone's notifications. New conversations started from the Mac go out as SMS.
- **No MMS sending.** You can view picture messages but not send them.
- **Phone → Mac clipboard needs a tap.** Android 10+ blocks background clipboard reads.
- **No screen mirroring or app streaming.** Use scrcpy or RustDesk alongside it.

## Build from source

Requirements:
- **Mac:** macOS 15+ with Xcode or the Command Line Tools (Swift 6).
- **Phone:** JDK 17+, the Android SDK (platform 36), and an emulator or a phone on adb.

```bash
git clone https://github.com/LVH-Tony/tandem.git && cd tandem
make android          # dist/Tandem.apk
make mac              # dist/Tandem.app (with the APK inside), copied to ~/Applications
make install-android  # adb install onto a connected phone
```

Notes:
- With only the Command Line Tools installed, the Makefile builds against the macOS 26.5 SDK. Newer SDKs need Xcode's SwiftUI macro plugin.
- Local Android builds are signed with your debug key unless you set up release signing ([docs/releasing.md](docs/releasing.md)).

## Tests

```bash
make test        # protocol crypto on Swift and Kotlin: shared test vectors, tamper, replay, wrong key, 0–1 MiB round trips
make e2e         # emulator + headless Mac core over Wi-Fi: 21 real flows
make e2e-relay   # the same through the relay (19)
make snap        # renders every Mac screen with sample data
```

The end-to-end suite drives the real Android app on an emulator against a headless build of the Mac core, using the emulator's own console. It covers:
- SMS in and out, contacts, calls (answer, decline, dial, hang up).
- Notification mirroring, replying to a messaging app's notification, find my phone.
- Photos (live add, thumbnail, original with SHA-256), files both ways with receiver confirmation, shared files.
- The link surviving backgrounding, forced Doze and fold changes, an interrupted download failing fast, and reconnects.
- Pairing safety: wrong keys refused, unconfirmed pairing links ignored.

[docs/fold-acceptance.md](docs/fold-acceptance.md) is the checklist used on a real Galaxy Z Fold 8.

## Project layout

```
mac/        Swift package: TandemKit (protocol, link, transfers), TandemUI (SwiftUI), the app,
            tandem-cli (headless Mac core for tests), tandem-snap (screenshot renderer)
android/    Kotlin + Jetpack Compose companion app
relay/      Cloudflare Worker + Durable Object relay
protocol/   Protocol spec and cross-language crypto test vectors
scripts/    Build, end-to-end tests, screenshots
docs/       Release process, device checklist, design notes
```

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). Security reports go through [SECURITY.md](SECURITY.md).

## Credits

[KDE Connect](https://kdeconnect.kde.org) worked out much of what an Android companion app needs to survive, and Tandem learned from it (no code copied; see [docs/kde-connect-lessons.md](docs/kde-connect-lessons.md)). Windows Phone Link set the bar for the experience.

## License

[MIT](LICENSE) © 2026 Tony Le
