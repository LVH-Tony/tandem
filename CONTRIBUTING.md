# Contributing

Thanks for helping. Tandem is small on purpose: one Mac, one phone, no accounts.

## Getting set up

See [Build from source](README.md#build-from-source). Then run:

```bash
make test       # must pass before any PR
make e2e        # needs a booted emulator; run it for changes to the protocol, link or phone features
```

## Ground rules

- **Protocol changes** go in [protocol/PROTOCOL.md](protocol/PROTOCOL.md) in the same PR. Anything touching crypto keeps `protocol/vectors.json` and both test suites in agreement.
- **No plaintext on the wire.** Everything after the hello is encrypted, and names and content never go in the hello.
- **Honest limits.** If Android or macOS forbids something, say so in the UI and the README instead of shipping a half-working toggle.
- **Native on each side:** SwiftUI on the Mac, Kotlin and Compose on Android.
- Keep PRs focused, and say how you tested them (emulator, which phone and Android version).

## Reporting bugs

Open an issue with:
- your phone model and Android version, and your macOS version;
- what you did, what you expected and what happened;
- logs if you can: `~/Library/Logs/Tandem/tandem.log` on the Mac, and `adb logcat -s Tandem TandemLink TandemXfer` on the phone.
