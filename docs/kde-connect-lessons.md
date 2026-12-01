# What we took from KDE Connect, and where we went our own way

KDE Connect solved the hard Android parts years ago. Tandem keeps its lessons and none of its code.

## Kept

- **Foreground service plus a battery-optimisation exemption.** Anything less dies on Samsung. `LinkService` runs as a `connectedDevice` foreground service, and the Stay connected row asks for the exemption.
- **Clipboard reads through a focused, invisible activity.** Android 10+ blocks background reads. `ClipboardActivity` reads on window focus and finishes at once. The quick-settings tile and the notification action both open it.
- **Notification filtering.** Skip ongoing, group-summary, media, progress and system notifications and our own, then mirror the rest. Per-app muting happens on the Mac.
- **Notification reply through `RemoteInput`.** This is also how RCS chats get answered, since RCS has no public API.
- **MMS details.** The sender is address type 137, text comes from `text/plain` parts and media from `content://mms/part/<id>`. MMS dates are in seconds and SMS dates in milliseconds.
- **Reconnect on network change** (`ConnectivityManager` callback) and **ask the notification listener to rebind** after updates.

## Changed

- **Pairing.** KDE Connect pairs with a key fingerprint confirmed on both screens. Tandem uses a QR code that carries a shared secret, so there's no second confirmation step, and the same secret keys the relay room.
- **Transport.** KDE Connect uses TLS over TCP with UDP broadcast discovery, and works only on the same network. Tandem uses WebSockets carrying ChaCha20-Poly1305 frames: on the LAN when possible, and otherwise through a Cloudflare relay that cannot read them.
- **Photos.** KDE Connect browses files over SFTP. Tandem has a photo protocol: MediaStore paging, thumbnails, originals with SHA-256 checks and live change pushes.
- **Calls.** Answer, decline, hang up and dial go through `TelecomManager`, and the Mac shows a call banner.
- **Mac app.** The Mac client is native SwiftUI, built to feel like Phone Link rather than a settings panel.
