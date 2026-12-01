#!/usr/bin/env python3
"""End-to-end test: headless Mac side (tandem-cli) <-> Android app on an emulator.

Usage: python3 scripts/e2e.py [--relay] [--only step,step] [--keep]
Needs: a booted emulator (adb devices), `make mac-debug` and `make android` built.
Over LAN the phone reaches the Mac at 10.0.2.2 (the emulator's host alias).
"""
import argparse, hashlib, json, os, queue, random, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
CLI = ROOT / "mac/.build/out/Products/Debug/tandem-cli"
APK = ROOT / "android/app/build/outputs/apk/debug/app-debug.apk"
PKG = "io.tandem.android"
RELAY = "https://tandem-relay.html-casino.workers.dev"
results = []


def adb(*a, check=False, timeout=60):
    r = subprocess.run([ADB, *a], capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f"adb {' '.join(a)}: {r.stderr.strip()}")
    return r.stdout.strip()


def sh(cmd):
    return adb("shell", cmd)


class Mac:
    """Drives tandem-cli over stdin/stdout JSON lines."""

    def __init__(self, store, port, lan=True, relay=True, new=True):
        args = [str(CLI), "serve", "--store", store, "--port", str(port), "--host", "10.0.2.2", "--relay", RELAY]
        if not lan:
            args.append("--no-lan")
        if not relay:
            args.append("--no-relay")
        if new:
            args.append("--new")
        self.p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1,
                                  env={**os.environ, "TANDEM_LOG": "1"}, stderr=open(Path(store).with_suffix(".log"), "a"))
        self.events = queue.Queue()
        self.replies = {}
        self.cv = threading.Condition()
        self.frames = []
        threading.Thread(target=self._read, daemon=True).start()
        self.link = self.wait_ev("link")["link"]

    def _read(self):
        for line in self.p.stdout:
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.cv:
                if ev.get("ev") == "reply":
                    self.replies[ev.get("tag")] = ev
                elif ev.get("ev") == "frame":
                    self.frames.append(ev["f"])
                self.events.put(ev)
                self.cv.notify_all()

    def wait_ev(self, kind, timeout=20):
        end = time.time() + timeout
        while time.time() < end:
            try:
                ev = self.events.get(timeout=max(0.05, end - time.time()))
            except queue.Empty:
                break
            if ev.get("ev") == kind:
                return ev
        raise TimeoutError(f"no {kind} event")

    def cmd(self, **c):
        self.p.stdin.write(json.dumps(c) + "\n")
        self.p.stdin.flush()

    def call(self, cmd, timeout=30, **kw):
        tag = f"t{random.randrange(1 << 30)}"
        self.cmd(cmd=cmd, tag=tag, **kw)
        end = time.time() + timeout
        with self.cv:
            while tag not in self.replies:
                left = end - time.time()
                if left <= 0:
                    raise TimeoutError(f"{cmd} timed out")
                self.cv.wait(left)
            return self.replies.pop(tag)

    def req(self, h, timeout=30):
        r = self.call("req", h=h, timeout=timeout + 2)
        if "error" in r:
            raise RuntimeError(r["error"])
        return r["f"], r.get("bodySha", "")

    def send(self, h):
        self.cmd(cmd="send", h=h)

    def wait_frame(self, pred, timeout=20, since=0):
        end = time.time() + timeout
        with self.cv:
            while True:
                for f in self.frames[since:]:
                    if pred(f):
                        return f
                left = end - time.time()
                if left <= 0:
                    raise TimeoutError("frame never came")
                self.cv.wait(left)

    def mark(self):
        with self.cv:
            return len(self.frames)

    def state(self):
        return self.call("state")["state"]

    def wait_connected(self, kind=None, timeout=40):
        end = time.time() + timeout
        while time.time() < end:
            s = self.state()
            if s.startswith("connected") and (kind is None or kind in s):
                return s
            time.sleep(0.5)
        raise TimeoutError(f"never connected ({self.state()})")

    def quit(self):
        try:
            self.cmd(cmd="quit")
            self.p.wait(timeout=3)
        except Exception:
            self.p.kill()


def step(name):
    def deco(fn):
        fn.step = name
        return fn
    return deco


def run(name, fn, *a):
    t = time.time()
    try:
        detail = fn(*a) or ""
        results.append((name, True, f"{time.time() - t:.1f}s {detail}"))
        print(f"ok   {name} ({time.time() - t:.1f}s) {detail}", flush=True)
    except Exception as e:
        results.append((name, False, str(e)))
        print(f"FAIL {name}: {e}", flush=True)


def wake():
    sh("svc power stayon true")
    sh("input keyevent KEYCODE_WAKEUP")
    sh("wm dismiss-keyguard")


def setup_phone():
    wake()
    if adb("shell", "whoami") == "root":  # root cannot post test notifications
        adb("unroot")
        time.sleep(3)
        adb("wait-for-device")
    adb("install", "-r", "-g", str(APK), check=True, timeout=180)
    for perm in ["READ_SMS", "SEND_SMS", "RECEIVE_SMS", "READ_CONTACTS", "WRITE_CONTACTS", "READ_PHONE_STATE", "READ_CALL_LOG",
                 "CALL_PHONE", "ANSWER_PHONE_CALLS", "READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO", "POST_NOTIFICATIONS", "CAMERA"]:
        sh(f"pm grant {PKG} android.permission.{perm}")
    sh(f"appops set {PKG} MANAGE_EXTERNAL_STORAGE allow")
    sh(f"cmd notification allow_listener {PKG}/{PKG}.feature.TandemNotificationListener")
    sh(f"dumpsys deviceidle whitelist +{PKG}")


def tap_text(label, timeout=12):
    """Taps the first on-screen element whose text is exactly `label` (as the user would)."""
    import re as _re
    end = time.time() + timeout
    wake()
    while time.time() < end:
        sh("uiautomator dump /sdcard/tandem-ui.xml")
        xml = adb("exec-out", "cat", "/sdcard/tandem-ui.xml")
        m = _re.search(r'text="' + _re.escape(label) + r'"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', xml)
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            sh(f"input tap {(x1 + x2) // 2} {(y1 + y2) // 2}")
            return True
        time.sleep(0.7)
    return False


def pair_phone(link, confirm=True):
    """Opens a pairing link. Tandem asks before pairing, so press Pair like the owner would."""
    sh(f"am start -W -a android.intent.action.VIEW -d '{link}' {PKG}")
    if confirm:
        assert tap_text("Pair"), "pairing confirmation never appeared"


# ---------------- steps ----------------

def t_connect(mac, kind):
    s = mac.wait_connected(kind)
    return s


def t_status(mac):
    m = mac.mark()
    adb("emu", "power", "capacity", "37")
    f = mac.wait_frame(lambda f: f.get("t") == "status" and f.get("battery") == 37, since=m, timeout=20)
    adb("emu", "power", "capacity", "81")
    return f"battery={f['battery']} device={f.get('device', {}).get('name')}"


def t_contacts(mac):
    # Insert "Ada Lovelace" with 5551234 once.
    if "Ada Lovelace" not in sh("content query --uri content://com.android.contacts/data --projection data1 --where \"data1='Ada Lovelace'\""):
        sh("content insert --uri content://com.android.contacts/raw_contacts --bind account_type:s: --bind account_name:s:")
        rid = sh("content query --uri content://com.android.contacts/raw_contacts --projection _id").strip().splitlines()[-1].split("_id=")[-1].strip()
        sh(f"content insert --uri content://com.android.contacts/data --bind raw_contact_id:i:{rid} --bind mimetype:s:vnd.android.cursor.item/name --bind data1:s:'Ada Lovelace'")
        sh(f"content insert --uri content://com.android.contacts/data --bind raw_contact_id:i:{rid} --bind mimetype:s:vnd.android.cursor.item/phone_v2 --bind data1:s:5551234 --bind data2:i:2")
    f, _ = mac.req({"t": "contacts.req"})
    names = [c["name"] for c in f["contacts"]]
    assert "Ada Lovelace" in names, names
    return f"{len(names)} contacts"


def t_sms_in(mac):
    m = mac.mark()
    body = f"hello from e2e {random.randrange(10000)}"
    adb("emu", "sms", "send", "5551234", body)
    f = mac.wait_frame(lambda f: f.get("t") == "sms.new" and f.get("message", {}).get("body") == body, since=m, timeout=30)
    tid = f["threadId"]
    th, _ = mac.req({"t": "sms.threads.req", "limit": 50})
    assert any(t["id"] == tid for t in th["threads"]), "thread missing"
    ms, _ = mac.req({"t": "sms.thread.req", "threadId": tid, "limit": 20})
    assert any(x["body"] == body for x in ms["messages"]), "message missing in thread"
    return f"thread {tid}"


def t_sms_out(mac):
    body = f"reply from mac {random.randrange(10000)}"
    f, _ = mac.req({"t": "sms.send", "addresses": ["5559876"], "body": body})
    assert f.get("ok"), f
    for _ in range(30):
        out = sh(f"content query --uri content://sms --projection address:body --where \"body='{body}'\"")
        if body in out:
            return "in phone provider"
        time.sleep(0.5)
    raise AssertionError("sent SMS not in provider")


def t_call(mac):
    m = mac.mark()
    adb("emu", "gsm", "call", "5551234")
    f = mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "ringing", since=m, timeout=20)
    who = f.get("name") or f.get("number")
    m2 = mac.mark()
    mac.send({"t": "call.answer"})
    mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "offhook", since=m2, timeout=15)
    m3 = mac.mark()
    mac.send({"t": "call.end"})
    try:
        mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "idle", since=m3, timeout=10)
        ended = "ended from Mac"
    except TimeoutError:
        adb("emu", "gsm", "cancel", "5551234")
        mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "idle", since=m3, timeout=10)
        ended = "END FROM MAC FAILED (cancelled by network)"
    log, _ = mac.req({"t": "call.log.req", "limit": 5})
    assert log["calls"], "empty call log"
    if "FAILED" in ended:
        raise AssertionError(ended)
    return f"caller={who}, answered, {ended}"


def t_call_decline(mac):
    m = mac.mark()
    adb("emu", "gsm", "call", "5550001")
    mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "ringing", since=m, timeout=20)
    m2 = mac.mark()
    mac.send({"t": "call.decline"})
    mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "idle", since=m2, timeout=10)
    return "declined"


def t_dial(mac):
    m = mac.mark()
    f, _ = mac.req({"t": "call.dial", "number": "5550002"})
    mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "offhook", since=m, timeout=15)
    mac.send({"t": "call.end"})
    mac.wait_frame(lambda f: f.get("t") == "call.state" and f.get("state") == "idle", since=m, timeout=15)
    return "dialed and hung up"


def t_notif(mac):
    m = mac.mark()
    tag = f"e2e{random.randrange(10000)}"
    f = None
    for attempt in range(3):  # the listener rebinds a few seconds after an install
        sh(f"cmd notification post -S bigtext -t 'Tandem test' {tag} 'Notification body {tag}'")
        try:
            f = mac.wait_frame(lambda f: f.get("t") == "notif.post" and tag in (f.get("text") or ""), since=m, timeout=8)
            break
        except TimeoutError:
            sh(f"cmd notification allow_listener {PKG}/{PKG}.feature.TandemNotificationListener")
    assert f, "notification never mirrored"
    icon, sha = mac.req({"t": "app.icon.req", "pkg": f["pkg"]})
    m2 = mac.mark()
    mac.send({"t": "notif.dismiss", "key": f["key"]})
    mac.wait_frame(lambda x: x.get("t") == "notif.remove" and x.get("key") == f["key"], since=m2, timeout=10)
    return f"app={f['app']} icon={'yes' if sha else 'no'} dismissed"


def make_jpeg(path, seed):
    # Tiny valid JPEG via sips from a generated PPM.
    w, h = 640, 480
    rnd = random.Random(seed)
    data = bytearray()
    for y in range(h):
        for x in range(w):
            data += bytes(((x * 255 // w + seed) % 256, (y * 255 // h) % 256, rnd.randrange(256) // 4 + 96))
    ppm = Path(path).with_suffix(".ppm")
    ppm.write_bytes(f"P6 {w} {h} 255\n".encode() + bytes(data))
    subprocess.run(["sips", "-s", "format", "jpeg", str(ppm), "--out", str(path)], capture_output=True, check=True)
    ppm.unlink()


def t_photos(mac, tmp):
    seed = random.randrange(1000)
    name = f"e2e_{seed}.jpg"
    local = Path(tmp) / name
    make_jpeg(local, seed)
    want = hashlib.sha256(local.read_bytes()).hexdigest()
    m = mac.mark()
    adb("push", str(local), f"/sdcard/DCIM/Camera/{name}", check=True)
    sh(f"am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/DCIM/Camera/{name}")
    # The emulator's scanner sometimes leaves a pushed file pending (hidden from apps); publish it like a camera would.
    for _ in range(10):
        time.sleep(0.5)
        row = sh(f"content query --uri content://media/external/images/media --projection is_pending --where \"_display_name='{name}'\"")
        if "is_pending=0" in row:
            break
        if "is_pending=1" in row:
            sh(f"content update --uri content://media/external/images/media --bind is_pending:i:0 --where \"_display_name='{name}'\"")
    mac.wait_frame(lambda f: f.get("t") == "photos.changed", since=m, timeout=25)
    item = None
    for _ in range(10):  # a change ping from earlier activity can land before this photo is indexed
        f, _ = mac.req({"t": "photos.req", "offset": 0, "limit": 30})
        item = next((i for i in f["items"] if i["name"] == name), None)
        if item:
            break
        time.sleep(1)
    assert item, "new photo not listed"
    _, tsha = mac.req({"t": "photo.thumb.req", "pid": item["id"]})
    assert tsha, "no thumbnail bytes"
    r = mac.call("getfile", h={"t": "photo.full.req", "pid": item["id"]}, timeout=60)
    assert r.get("sha256") == want, f"sha mismatch {r}"
    return f"total={f['total']} thumb ok, full sha256 match"


def t_files(mac, tmp):
    name = f"e2e_file_{random.randrange(10000)}.bin"
    local = Path(tmp) / name
    local.write_bytes(os.urandom(3 * 1024 * 1024 + 12345))
    want = hashlib.sha256(local.read_bytes()).hexdigest()
    r = mac.call("file", path=str(local), timeout=120)
    assert r.get("ok"), r
    for _ in range(40):
        if name in sh("ls /sdcard/Download/Tandem/"):
            break
        time.sleep(0.5)
    back = Path(tmp) / ("back_" + name)
    time.sleep(1)
    adb("pull", f"/sdcard/Download/Tandem/{name}", str(back), check=True)
    assert hashlib.sha256(back.read_bytes()).hexdigest() == want, "mac->phone sha mismatch"
    ls, _ = mac.req({"t": "fs.list", "path": "/Download/Tandem"})
    assert any(e["name"] == name for e in ls["entries"]), "fs.list missing file"
    r = mac.call("getfile", h={"t": "fs.get", "path": f"/Download/Tandem/{name}"}, timeout=120)
    assert r.get("sha256") == want, f"phone->mac sha mismatch {r}"
    return "3.0 MiB both ways, sha256 match"


def t_clip(mac):
    # The emulator mirrors its clipboard into the host Mac's, so save and restore the user's clipboard.
    saved = subprocess.run(["pbpaste"], capture_output=True).stdout
    try:
        return _clip(mac)
    finally:
        subprocess.run(["pbcopy"], input=saved)


def _clip(mac):
    text = f"clip from mac {random.randrange(10000)}"
    mac.send({"t": "clip", "text": text})
    time.sleep(1.5)
    m = mac.mark()
    adb("root")
    time.sleep(2)
    sh(f"am start -n {PKG}/.ui.ClipboardActivity")
    try:
        f = mac.wait_frame(lambda f: f.get("t") == "clip", since=m, timeout=15)
    finally:
        adb("unroot")
        time.sleep(3)
        adb("wait-for-device")
    assert f.get("text") == text, f
    return "mac->phone->mac round trip"


def t_share(mac):
    m = mac.mark()
    sh(f"am start -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT https://example.com/e2e -n {PKG}/.ui.ShareActivity")
    f = mac.wait_frame(lambda f: f.get("t") == "share.url", since=m, timeout=15)
    return f["url"]


def t_ring(mac):
    adb("logcat", "-c")  # only this invocation counts
    mac.send({"t": "ring", "on": True})
    time.sleep(2)
    out = adb("logcat", "-d", "-s", "Tandem:I")
    mac.send({"t": "ring", "on": False})
    assert "Ringing from the Mac" in out, "no ring log"
    return "rang and stopped"


def t_notif_reply(mac):
    """Reply to a real messaging-app notification through its RemoteInput action (the RCS reply path)."""
    m = mac.mark()
    tag = random.randrange(10000)
    adb("emu", "sms", "send", "5557777", f"reply test {tag}")
    f = mac.wait_frame(lambda f: f.get("t") == "notif.post" and f"reply test {tag}" in (f.get("text") or "")
                       and any(a.get("input") for a in f.get("actions") or []), since=m, timeout=30)
    action = next(a for a in f["actions"] if a.get("input"))
    reply = f"answered from mac {tag}"
    r, _ = mac.req({"t": "notif.action", "key": f["key"], "action": action["id"], "text": reply})
    for _ in range(40):
        if reply in sh(f"content query --uri content://sms --projection body --where \"body='{reply}'\""):
            return f"{f['app']} sent the reply"
        time.sleep(0.5)
    raise AssertionError("reply never reached the SMS provider")


def t_background(mac):
    """App in the background and the device in Doze: the link must still carry an SMS."""
    sh("input keyevent KEYCODE_HOME")
    sh("dumpsys deviceidle force-idle")
    time.sleep(8)
    try:
        assert mac.state().startswith("connected"), "dropped in background"
        m = mac.mark()
        body = f"while dozing {random.randrange(10000)}"
        adb("emu", "sms", "send", "5551234", body)
        mac.wait_frame(lambda f: f.get("t") == "sms.new" and f.get("message", {}).get("body") == body, since=m, timeout=30)
    finally:
        # unforce alone leaves the device in deep idle (which defers media scans etc.): reset Doze fully.
        sh("dumpsys deviceidle unforce")
        sh("dumpsys deviceidle disable")
        sh("dumpsys deviceidle enable")
        sh("input keyevent KEYCODE_WAKEUP")
    return "SMS delivered while backgrounded + forced idle"


def t_fold(mac):
    """Folding and unfolding recreates the activity: the link must stay up and must not re-pair."""
    sh(f"am start -n {PKG}/.ui.MainActivity")
    adb("logcat", "-c")
    for state in ["fold", "unfold", "fold", "unfold"]:
        adb("emu", state)
        time.sleep(2.5)
    assert mac.state().startswith("connected"), "link dropped across fold changes"
    out = adb("logcat", "-d", "-s", "Tandem:I")
    assert "Paired with" not in out, "activity re-paired on recreate"
    return "4 fold changes, still connected, no re-pair"


def t_interrupted(mac, tmp):
    """Killing the phone app mid-download must fail the Mac's request fast, not after 10 minutes."""
    big = "/sdcard/Download/Tandem/e2e_big.bin"
    if "e2e_big.bin" not in sh("ls /sdcard/Download/Tandem/"):
        sh(f"dd if=/dev/urandom of={big} bs=1048576 count=60")
    t0 = time.time()
    mac.cmd(cmd="getfile", tag="big", h={"t": "fs.get", "path": "/Download/Tandem/e2e_big.bin"}, timeout=600)
    time.sleep(1.5)
    sh(f"am force-stop {PKG}")
    end = time.time() + 20
    while time.time() < end:
        with mac.cv:
            r = mac.replies.pop("big", None)
        if r:
            assert "error" in r, f"download claimed success after the phone died: {r}"
            took = time.time() - t0
            sh(f"am start -n {PKG}/.ui.MainActivity")
            mac.wait_connected(timeout=40)
            return f"failed after {took:.1f}s ({r['error']}), reconnected"
        time.sleep(0.3)
    sh(f"am start -n {PKG}/.ui.MainActivity")
    raise AssertionError("download still waiting 20 s after the phone app died")


def t_link_needs_confirm(mac, store_dir, port):
    """An external tandem://pair link must not change the pairing until the owner presses Pair."""
    other = Mac(str(Path(store_dir) / "other.json"), port, relay=False)
    try:
        pair_phone(other.link, confirm=False)
        time.sleep(6)
        assert not other.state().startswith("connected"), "an unconfirmed link paired the phone"
        sh("input keyevent KEYCODE_BACK")  # dismiss the dialog
        time.sleep(1)
        assert mac.state().startswith("connected"), "the trusted Mac lost the phone"
        return "dialog shown, nothing changed until confirmed"
    finally:
        other.quit()


def t_share_file(mac, tmp):
    """Share a photo from another app to the Mac: it must arrive byte-identical."""
    row = sh("content query --uri content://media/external/images/media --projection _id:_display_name --sort '_id DESC'").splitlines()[0]
    pid = row.split("_id=")[1].split(",")[0]
    name = row.split("_display_name=")[1].strip()
    local = Path(tmp) / ("orig_" + name)
    adb("pull", f"/sdcard/DCIM/Camera/{name}", str(local))
    want = hashlib.sha256(local.read_bytes()).hexdigest()
    m = mac.mark()
    sh(f"am start -a android.intent.action.SEND -t image/jpeg --eu android.intent.extra.STREAM content://media/external/images/media/{pid} --grant-read-uri-permission -n {PKG}/.ui.ShareActivity")
    ev = None
    end = time.time() + 30
    while time.time() < end and ev is None:
        try:
            e = mac.events.get(timeout=1)
            if e.get("ev") == "file":
                ev = e
        except queue.Empty:
            pass
    assert ev, "shared file never reached the Mac"
    assert ev.get("sha256") == want, "shared file differs"
    return f"{name} arrived, sha256 match"


def t_reconnect(mac_factory, store, port):
    mac = mac_factory(new=False)
    t0 = time.time()
    mac.wait_connected(timeout=30)
    return mac, f"reconnected in {time.time() - t0:.1f}s"


def t_wrong_secret(store_dir, port):
    """A phone holding a different secret must never get a session."""
    good = Mac(str(Path(store_dir) / "good.json"), port, relay=False)
    try:
        evil_link = good.link.split("s=")[0] + "s=" + "A" * 43 + "&" + good.link.split("s=")[1].split("&", 1)[1]
        pair_phone(evil_link)
        time.sleep(10)
        st = good.state()
        assert not st.startswith("connected"), "wrong secret connected!"
        log = Path(store_dir, "good.log").read_text()
        assert "proof mismatch" in log, "no proof mismatch logged"
        return "rejected (proof mismatch)"
    finally:
        good.quit()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--relay", action="store_true", help="relay only (no LAN)")
    ap.add_argument("--only", default="")
    args = ap.parse_args()
    only = set(filter(None, args.only.split(",")))
    want = lambda n: not only or n in only
    tmp = tempfile.mkdtemp(prefix="tandem-e2e-")
    store = str(Path(tmp) / "mac.json")
    port = 47391
    print(f"e2e in {tmp} ({'relay' if args.relay else 'lan'})", flush=True)
    setup_phone()
    factory = lambda new=True: Mac(store, port, lan=not args.relay, relay=args.relay, new=new)
    mac = factory()
    pair_phone(mac.link)
    kind = "relay" if args.relay else "lan"
    run(f"connect over {kind}", t_connect, mac, kind)
    if want("status"): run("phone status (battery change)", t_status, mac)
    if want("contacts"): run("contacts", t_contacts, mac)
    if want("sms"): run("incoming SMS reaches Mac", t_sms_in, mac)
    if want("sms"): run("Mac sends SMS", t_sms_out, mac)
    if want("notif"): run("notification mirror + dismiss", t_notif, mac)
    if want("photos"): run("photos: live add, thumb, original", t_photos, mac, tmp)
    if want("files"): run("files both ways + browse", t_files, mac, tmp)
    if want("share"): run("share link to Mac", t_share, mac)
    if "clip" in only: run("clipboard round trip", t_clip, mac)  # opt-in: it touches the host clipboard
    if want("ring"): run("find my phone", t_ring, mac)
    if want("reply"): run("reply to a messaging notification from the Mac", t_notif_reply, mac)
    if want("background"): run("background + Doze keep the link", t_background, mac)
    if want("fold"): run("fold/unfold while connected", t_fold, mac)
    if want("interrupt"): run("interrupted download fails fast", t_interrupted, mac, tmp)
    if want("sharefile"): run("share a photo from another app to the Mac", t_share_file, mac, tmp)
    if want("confirm") and not args.relay: run("external pairing link needs confirmation", t_link_needs_confirm, mac, tmp, port + 2)
    if want("calls"): run("incoming call: answer + hang up from Mac", t_call, mac)
    if want("calls"): run("incoming call: decline from Mac", t_call_decline, mac)
    if want("calls"): run("dial from Mac", t_dial, mac)
    if want("reconnect"):
        mac.quit()
        def rc():
            nonlocal mac
            mac, d = t_reconnect(factory, store, port)
            return d
        run("Mac restarts, phone reconnects", rc)
    mac.quit()
    if want("wrongsecret") and not args.relay:
        run("wrong secret is rejected", t_wrong_secret, tmp, port + 1)
    passed = sum(1 for r in results if r[1])
    print(f"\n{passed}/{len(results)} passed")
    Path(ROOT / ".100x" / f"e2e-{kind}.json").write_text(json.dumps(results, indent=1))
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
