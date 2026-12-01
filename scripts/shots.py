#!/usr/bin/env python3
"""Shoot the Mac UI (offscreen renders with sample data) and the Android app (emulator, folded and unfolded),
then build a contact sheet. Usage: python3 scripts/shots.py <label> [--no-android] [--no-mac]"""
import os, subprocess, sys, time
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
label = sys.argv[1]
out = ROOT / ".100x/shots" / label
out.mkdir(parents=True, exist_ok=True)


def adb(*a):
    return subprocess.run([ADB, *a], capture_output=True, text=True).stdout


def android_shot(name):
    adb("shell", "screencap", "-p", "/sdcard/tandem-shot.png")
    adb("pull", "/sdcard/tandem-shot.png", str(out / f"android-{name}.png"))


if "--no-android" not in sys.argv:
    adb("shell", "svc", "power", "stayon", "true")
    adb("shell", "locksettings", "set-disabled", "true")
    adb("shell", "input", "keyevent", "KEYCODE_WAKEUP")
    adb("shell", "wm", "dismiss-keyguard")
    for state in ["unfold", "fold"]:
        adb("emu", state)
        time.sleep(3)
        adb("shell", "wm", "dismiss-keyguard")
        adb("shell", "am", "start", "-n", "io.tandem.android/.ui.MainActivity")
        time.sleep(3)
        adb("shell", "cmd", "uimode", "night", "no")
        time.sleep(1.5)
        android_shot(f"{state}ed-light")
        adb("shell", "cmd", "uimode", "night", "yes")
        time.sleep(2.5)
        android_shot(f"{state}ed-dark")
    adb("shell", "cmd", "uimode", "night", "no")
    adb("emu", "unfold")

if "--no-mac" not in sys.argv:
    snap = ROOT / "mac/.build/out/Products/Debug/tandem-snap"
    photos = ROOT / "assets/sample-photos"
    subprocess.run([str(snap), str(out), str(photos)] if photos.exists() else [str(snap), str(out)], capture_output=True)

# Contact sheet
files = sorted(p for p in out.glob("*.png") if p.name != "contact-sheet.png")
thumbs = []
for f in files:
    im = Image.open(f).convert("RGB")
    im.thumbnail((560, 420))
    thumbs.append((f.stem, im))
cols = 4
cw, ch = 580, 460
rows = (len(thumbs) + cols - 1) // cols
sheet = Image.new("RGB", (cols * cw, rows * ch), (238, 239, 243))
d = ImageDraw.Draw(sheet)
try:
    font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 18)
except Exception:
    font = ImageFont.load_default()
for i, (name, im) in enumerate(thumbs):
    x, y = (i % cols) * cw + 10, (i // cols) * ch + 10
    sheet.paste(im, (x, y + 26))
    d.text((x, y), name, fill=(40, 40, 50), font=font)
sheet.save(out / "contact-sheet.png")
print(f"{len(thumbs)} shots, sheet at {out / 'contact-sheet.png'}")
