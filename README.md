# Tandem

Phone Link for your Mac and your Galaxy Z Fold 8. Texts, calls, notifications, photos, clipboard and files from the phone, in one native Mac window and the menu bar. End-to-end encrypted: on the same Wi-Fi the two talk directly, and anywhere else through a relay that never sees names or content, only a random room id and the timing and size of encrypted frames.

> **Tested on:** a Pixel 9 Pro Fold emulator (Android 16) with the real Mac app and the deployed relay. It has **not run on a physical Galaxy Z Fold 8 yet**. Do the 12-step pass in [docs/fold-acceptance.md](docs/fold-acceptance.md) on first use.

## Install

**Mac** (macOS 15+, no Xcode needed, Command Line Tools are enough):

```bash
make mac
```

This builds `dist/Tandem.app`, signs it ad-hoc and copies it to `~/Applications`. The first time you open it, macOS asks to allow local network access and notifications. Allow both.

**Phone** (Android 13+). Plug in the Fold with USB debugging on, or pair it with `adb pair` for wireless debugging, then:

```bash
make install-android
```

Installing over adb matters. Android 13+ blocks notification access and SMS permissions for apps sideloaded from a browser or file manager ("restricted setting"). If you install `dist/Tandem.apk` some other way, open **Settings → Apps → Tandem → ⋮ → Allow restricted settings** before granting those.

## Pair

1. Open Tandem on the Mac. It shows a QR code. To install the phone app without a cable, choose **Get the Android app** and scan that code with the phone's camera instead.
2. Open Tandem on the phone, tap **Scan the code**, and press **Pair** on the confirmation. Pairing always asks first. Replacing a Mac that is already paired also asks for the phone's lock, so a stray link cannot hand your phone to another Mac.
3. On the phone, tap **Allow** on each feature row. On a Samsung, also allow **Stay connected**, which turns off battery optimisation; without it, One UI stops the app in the background.

That's it. The phone reconnects by itself after reboots, network changes and app updates.

## What it does

| Phone Link feature | Tandem |
|---|---|
| Messages | SMS/MMS conversations with contact names and photos, picture messages, send texts from the Mac keyboard. RCS chats (Google Messages / Samsung Messages) appear too, rebuilt from their notifications, and replies go back as RCS |
| Calls | Incoming-call banner with Answer/Decline, hang up, dial from the Mac or from any contact, call history |
| Notifications | Live mirror as native Mac banners and a feed. Reply inline, run actions, dismiss on the phone, mute apps |
| Photos | Recent photos and videos with live thumbnails. New shots appear within seconds. Open, save, drag to Finder, delete (you confirm on the phone). Optional auto-import to `~/Pictures/Tandem` |
| Copy & paste | Mac → phone automatically (password-manager copies are skipped). Phone → Mac with the **Send clipboard** button, quick-settings tile or notification action |
| Files | Drop files on the window or the menu bar's Send button and they land in `Download/Tandem` on the phone. Share from any phone app to the Mac's Downloads. Browse the phone's storage from the Mac |
| Phone status | Battery, charging, signal, network, Wi-Fi, ringer and Do Not Disturb, in the sidebar and the menu bar |
| Find my phone | **Ring** plays at full alarm volume even on silent |
| Continue on PC | Share a link from the phone and it opens in the Mac's browser |

## What it cannot do

- **Call audio stays on the phone** or its earbuds. Android does not let apps capture or route call audio, and macOS cannot act as a hands-free headset.
- **RCS shows only what arrives while Tandem runs.** Android has no RCS API, so chats are rebuilt from notifications: no older history, and you can reply only while their latest message is still in the phone's notifications. New conversations started from the Mac go out as SMS.
- **No MMS sending**, so no picture messages from the Mac. Group texts go out as separate SMS.
- **No screen mirroring or app streaming**, by choice.
- **Phone → Mac clipboard needs a tap** (quick-settings tile, notification button or share). Android 10+ blocks background clipboard reads, and One UI 8 / Android 17 no longer logs the clipboard event that KDE Connect's workaround watches.

## How it works

```
Mac (SwiftUI)  ── WebSocket on :47390 (Bonjour _tandem._tcp) ──  Phone (Kotlin/Compose)
       └──────────── wss://tandem-relay…workers.dev/r/<room> ────────────┘
```

- The QR code carries a 32-byte secret. HKDF derives the relay room id and the hello key from it, and every connection derives fresh per-session keys from both sides' nonces.
- Every frame is ChaCha20-Poly1305 with a per-direction counter. A tampered, replayed or reordered frame ends the session.
- The phone tries the Mac on the LAN first (the addresses in the pairing code, then Bonjour), falls back to the relay, and moves back to the LAN when it can.
- The full spec is in [protocol/PROTOCOL.md](protocol/PROTOCOL.md).

Layout: `mac/` holds the Swift package (TandemKit core, TandemUI views, the app, a headless `tandem-cli` for tests and a `tandem-snap` UI renderer). `android/` holds the Gradle app, `relay/` the Cloudflare Worker, `protocol/` the spec and test vectors, and `scripts/` the build, shots and end-to-end tests.

## Tests

```bash
make test        # crypto test vectors on both sides, plus tamper, replay and wrong-key cases
make e2e         # emulator <-> headless Mac over LAN: 21 real flows
make e2e-relay   # the same over the deployed relay (19; the two pairing tests run on LAN only)
make snap        # renders every Mac screen with sample data
```

The flows: SMS in and out, contacts, notification mirror and dismiss, replying to a messaging app's notification, photos (live add, thumbnail, original with SHA-256), files both ways with receiver confirmation, share a link, find my phone, calls (answer, decline, dial, hang up), the link surviving the background, forced Doze and fold changes, an interrupted download failing in about 2 s, reconnect after the Mac restarts, a photo shared from another app arriving byte-identical, an external pairing link changing nothing until you press Pair, and a wrong pairing key being refused.

Not automated: native Mac banners and photo auto-import live in the GUI layer, and are checked by hand and in renders.

`make e2e` needs a booted emulator (`emulator -avd tandem_fold`). Every flow uses the emulator's own console (`adb emu sms send`, `adb emu gsm call` and so on), so no real texts or calls go out. The clipboard test changes the host clipboard through the emulator's clipboard mirroring, so it only runs with `--only clip`.

## Relay

```bash
make relay
```

This deploys `relay/` with Wrangler to your Cloudflare account. It runs on the Workers free tier: one SQLite-backed Durable Object per pairing, using hibernating WebSockets. To use another relay, change `Pairing.defaultRelay` in `mac/Sources/TandemKit/Pairing.swift` and pair again.

## Build notes

- Swift builds against the macOS 26.5 SDK, because the 27 SDK's SwiftUI macros need Xcode's plugin. The Makefile picks the right SDK.
- `mac/.build` is a symlink to `~/Library/Caches/tandem-build`. Builds inside this folder hit SQLite "disk I/O error"s, probably because a sync tool hard-links files here.

## License

Private project, no license granted. Pick one before publishing the source.
