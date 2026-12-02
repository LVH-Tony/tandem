# Releasing

Releases are built by GitHub Actions ([.github/workflows/release.yml](../.github/workflows/release.yml)) when a version tag is pushed:

```bash
echo 1.0.1 > VERSION
git commit -am "Release 1.0.1"
git tag v1.0.1
git push origin main v1.0.1
```

The workflow tests both sides, builds a signed `Tandem-<version>.apk` and `Tandem-<version>-mac.zip` (the APK is bundled inside the Mac app for the "Get the Android app" QR code), and publishes them with `SHA256SUMS.txt` on the Releases page.

## Android signing

Every release must be signed with the same key, or Android refuses to update an installed copy. The key lives outside the repo:

- Locally, in `~/.config/tandem/release.jks` and `~/.config/tandem/keystore.properties`. `make android` picks them up automatically, and falls back to the debug key if they're missing.
- In CI, in these repository secrets: `TANDEM_KEYSTORE_B64` (the keystore, base64-encoded), `TANDEM_KEYSTORE_PASSWORD`, `TANDEM_KEY_ALIAS` and `TANDEM_KEY_PASSWORD`.

Back up the keystore and its password somewhere safe, such as a password manager. If it is lost, users have to uninstall and pair again to get the next release.

## Mac signing

The Mac app is ad-hoc signed, not notarized, so users see a one-time Gatekeeper prompt (the README explains it). To remove the prompt, sign with a Developer ID certificate and notarize in `scripts/build-mac.sh` (`codesign --options runtime` plus `xcrun notarytool submit`).
