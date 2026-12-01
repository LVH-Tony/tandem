# First run on the Galaxy Z Fold 8

Everything so far ran on a Pixel 9 Pro Fold emulator (Android 16) against the real Mac app and the deployed relay. Samsung's One UI adds its own background limits and permission screens, so do this pass once on the real phone. Use your own number or a friend's for the SMS and call steps.

| # | Do this | Expect |
|---|---|---|
| 1 | `make install-android` with the Fold on USB or wireless debugging | Tandem installs. No "restricted setting" block, because it came over adb |
| 2 | Open Tandem on the Mac, scan its code with the Fold, press **Pair** | "Galaxy Z Fold8 is linked" on the Mac, Finish setup on the phone |
| 3 | Allow all six rows, including **Stay connected** | 6 of 6 on |
| 4 | Lock the phone and wait 30 minutes, then send it a text from another phone | The text shows on the Mac within a few seconds |
| 5 | Reply from the Mac | The reply arrives on the other phone, sent from your number |
| 6 | Call the Fold from another phone and press Answer on the Mac, then hang up from the Mac | The call connects, with audio on the Fold, then ends |
| 7 | Take a photo | It appears in Photos on the Mac within about 2 s. Open it and drag it to Finder |
| 8 | Fold and unfold, then switch Wi-Fi off on the phone | It stays connected over the relay ("Connected · Internet") |
| 9 | Switch Wi-Fi back on | Within about 30 s it moves back to "Connected · Wi-Fi" |
| 10 | Reboot the phone | It reconnects on its own after unlock |
| 11 | Share a file from the Fold to the Mac, then drop a file on the Mac window | Both land in Downloads, with a notification only once saved |
| 12 | Press Ring on the Mac with the phone on silent | It rings at full volume. Tap Stop |

If a step fails, the Mac log is at `~/Library/Logs/Tandem/tandem.log`, and `adb logcat -s Tandem TandemLink TandemXfer` shows the phone side.

## Results on the real Fold (SM-F976B, Android 17, One UI 8), 2026-12-02

| Area | Result |
|---|---|
| Install over wireless adb, pair, setup checklist | pass |
| Connection | pass: relay first, then direct Wi-Fi within 1 s to 34 s. A drop about once a minute (OkHttp pong deadline) was found and fixed; not re-verified over a long run |
| SMS in and out | pass: Mac sends confirmed by the radio |
| RCS chats | **found on this phone**: most chats are RCS, so the Messages pane looked empty. Fixed: chats are rebuilt from Google Messages notifications and replies go back as RCS. Pass |
| Notifications | pass in the app. Mac banners need macOS permission (System Settings › Notifications › Tandem) |
| Calls | pass: incoming with contact name, answer, hang up, dial from the Mac. Mute pass. **Speaker toggle untested** after the legacy-switch fallback; the first attempt was overridden by Telecom |
| Keypad / hold / record | not possible without being the default dialer (no call-companion role on Android 17); owner chose mute + speaker only |
| Clipboard | Mac → phone automatic: pass. Phone → Mac: one tap (tile, notification, share): pass. Automatic phone → Mac is impossible on One UI 8 (no log trigger), so it was removed |
| Files | pass both ways (phone share → Mac Downloads, Mac → phone Downloads/Tandem) |
| Find my phone | pass after fix: lock-screen page with Stop. Vibration that kept going after Stop was fixed |
| Mac sidebar | pages did not switch: fixed with plain buttons; owner to confirm |
| Not yet run | Wi-Fi off → relay → back to Wi-Fi, reboot recovery, photo auto-import, 30-minute locked delivery |
