# Tandem build entry points. The macOS 27 SDK needs Xcode's SwiftUI macro plugin, so build against 26.5.
SDK ?= $(firstword $(wildcard /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk) $(shell xcrun --show-sdk-path))
ADB ?= $(HOME)/Library/Android/sdk/platform-tools/adb

.PHONY: mac mac-debug android install-android relay test e2e e2e-relay snap

mac: android    ## Build Tandem.app (with the phone app inside) into dist/ and copy it to ~/Applications
	SDKROOT=$(SDK) ./scripts/build-mac.sh

mac-debug:
	cd mac && SDKROOT=$(SDK) swift build

android:        ## Build the Android APK into dist/
	cd android && ./gradlew -q :app:assembleRelease && mkdir -p ../dist && cp app/build/outputs/apk/release/app-release.apk ../dist/Tandem.apk

install-android: android  ## Install on the phone over USB/wireless adb (avoids Android's restricted-settings block)
	$(ADB) install -r dist/Tandem.apk

relay:          ## Deploy the relay Worker
	cd relay && npm install --silent && npx wrangler deploy

test: mac-debug ## Crypto vectors on both sides
	python3 protocol/gen_vectors.py >/dev/null
	./mac/.build/out/Products/Debug/tandem-selftest
	cd android && ./gradlew -q :app:testDebugUnitTest

e2e: mac-debug  ## End-to-end against a booted emulator, over LAN
	cd android && ./gradlew -q :app:assembleDebug
	python3 scripts/e2e.py

e2e-relay: mac-debug
	cd android && ./gradlew -q :app:assembleDebug
	python3 scripts/e2e.py --relay

snap: mac-debug ## Render the Mac UI with sample data to .100x/shots/mac
	./mac/.build/out/Products/Debug/tandem-snap .100x/shots/mac
