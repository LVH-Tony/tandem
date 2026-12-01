import AppKit
import Foundation

// Sample data for snapshots and previews. Every name and number here is made up.

private let now = Date().timeIntervalSince1970 * 1000
private func ago(_ minutes: Double) -> Int64 { Int64(now - minutes * 60_000) }

func sampleAppIcon(_ letter: String, _ a: NSColor, _ b: NSColor) -> NSImage {
    let img = NSImage(size: NSSize(width: 96, height: 96))
    img.lockFocus()
    let path = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 96, height: 96), xRadius: 22, yRadius: 22)
    NSGradient(starting: a, ending: b)?.draw(in: path, angle: -60)
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 50, weight: .bold), .foregroundColor: NSColor.white]
    let s = NSAttributedString(string: letter, attributes: attrs)
    let sz = s.size()
    s.draw(at: NSPoint(x: (96 - sz.width) / 2, y: (96 - sz.height) / 2))
    img.unlockFocus()
    return img
}

func samplePhoto(_ i: Int, dir photoDir: URL?) -> NSImage {
    if let dir = photoDir {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        if !files.isEmpty, let img = NSImage(contentsOf: files[i % files.count]) { return img }
    }
    let palettes: [(NSColor, NSColor)] = [
        (.systemOrange, .systemPink), (.systemTeal, .systemBlue), (.systemIndigo, .systemPurple),
        (.systemGreen, .systemTeal), (.systemYellow, .systemOrange), (.systemBlue, .systemCyan),
    ]
    let p = palettes[i % palettes.count]
    let img = NSImage(size: NSSize(width: 360, height: 360))
    img.lockFocus()
    NSGradient(starting: p.0, ending: p.1)?.draw(in: NSRect(x: 0, y: 0, width: 360, height: 360), angle: Double(30 + i * 37 % 120))
    NSColor.white.withAlphaComponent(0.25).setFill()
    NSBezierPath(ovalIn: NSRect(x: 40 + i * 23 % 160, y: 180 + i * 17 % 90, width: 90, height: 90)).fill()
    NSColor.black.withAlphaComponent(0.18).setFill()
    let hill = NSBezierPath()
    hill.move(to: NSPoint(x: 0, y: 0)); hill.line(to: NSPoint(x: 0, y: 120 + i * 13 % 60))
    hill.curve(to: NSPoint(x: 360, y: 90 + i * 29 % 80), controlPoint1: NSPoint(x: 120, y: 220), controlPoint2: NSPoint(x: 240, y: 40))
    hill.line(to: NSPoint(x: 360, y: 0)); hill.close(); hill.fill()
    img.unlockFocus()
    return img
}


public extension PreviewData {
  static func sample(photos photoDir: URL? = nil, ringing: Bool = false, failedSend: Bool = false) -> PreviewData {
    var d = PreviewData()
    d.status.battery = 76
    d.status.charging = false
    d.status.signal = 3
    d.status.network = "5G"
    d.status.carrier = "Viettel"
    d.status.wifi = true
    d.status.ringer = "vibrate"
    d.status.device = .init(name: "Galaxy Z Fold8", model: "SM-F976B", android: "16", maker: "samsung")
    d.contacts = [
        Contact(id: "1", name: "Mai Nguyen", numbers: [.init(n: "+84 90 123 4567", label: "Mobile")], photo: false),
        Contact(id: "2", name: "Sam Okafor", numbers: [.init(n: "+1 415 555 0134", label: "Mobile")], photo: false),
        Contact(id: "3", name: "Hà My", numbers: [.init(n: "+84 93 555 0188", label: "Mobile")], photo: false),
        Contact(id: "4", name: "Jordan Lee", numbers: [.init(n: "+65 8123 4567", label: "Work")], photo: false),
        Contact(id: "5", name: "Mom", numbers: [.init(n: "+84 28 3822 1111", label: "Home")], photo: false),
        Contact(id: "6", name: "Bao Pham", numbers: [.init(n: "+84 91 777 2020", label: "Mobile")], photo: false),
    ]
    d.threads = [
        SmsThread(id: "11", addresses: ["+84 90 123 4567"], snippet: "Perfect, see you at 7 then! I'll grab the table by the window", date: ago(3), unread: true, hasMms: false, count: 12),
        SmsThread(id: "12", addresses: ["+1 415 555 0134"], snippet: "The deploy went out clean, dashboards look normal", date: ago(52), unread: false, hasMms: false, count: 40),
        SmsThread(id: "13", addresses: ["+84 28 3822 1111"], snippet: "Photo", date: ago(190), unread: true, hasMms: true, count: 88),
        SmsThread(id: "14", addresses: ["+65 8123 4567", "+84 91 777 2020"], snippet: "Bao: I can do Thursday after 3", date: ago(60 * 22), unread: false, hasMms: false, count: 9),
        SmsThread(id: "15", addresses: ["VCB"], snippet: "Your OTP is 482 913. Do not share it with anyone.", date: ago(60 * 30), unread: false, hasMms: false, count: 3),
        SmsThread(id: "16", addresses: ["+84 93 555 0188"], snippet: "haha ok, sending the files tonight", date: ago(60 * 70), unread: false, hasMms: false, count: 21),
        SmsThread(id: "17", addresses: ["Grab"], snippet: "Your driver is arriving in 2 minutes", date: ago(60 * 120), unread: false, hasMms: false, count: 6),
    ]
    d.messages["11"] = [
        SmsMessage(id: "a1", kind: "sms", address: "+84 90 123 4567", body: "Are we still on for dinner tonight?", date: ago(64), box: 1, read: true, parts: nil),
        SmsMessage(id: "a2", kind: "sms", address: "+84 90 123 4567", body: "Yes! Running a bit late from the office though", date: ago(60), box: 2, read: true, parts: nil),
        SmsMessage(id: "a3", kind: "sms", address: "+84 90 123 4567", body: "How does 7 sound?", date: ago(59.5), box: 2, read: true, parts: nil),
        SmsMessage(id: "a4", kind: "sms", address: "+84 90 123 4567", body: "Totally fine. The place on Pasteur, the one with the garden?", date: ago(20), box: 1, read: true, parts: nil),
        SmsMessage(id: "a5", kind: "sms", address: "+84 90 123 4567", body: "That one. I booked under Tony", date: ago(8), box: 2, read: true, parts: nil),
        SmsMessage(id: "a6", kind: "sms", address: "+84 90 123 4567", body: "Perfect, see you at 7 then! I'll grab the table by the window", date: ago(3), box: 1, read: false, parts: nil),
    ]
    d.notifications = [
        PhoneNotification(key: "n1", pkg: "org.telegram.messenger", app: "Telegram", title: "Linh (Design)", text: "Pushed the new onboarding screens to Figma, can you take a look before standup?", time: ago(1), actions: [.init(id: "0", title: "Reply", input: true), .init(id: "1", title: "Mark as read", input: false)], silent: false, call: false),
        PhoneNotification(key: "n2", pkg: "com.google.android.gm", app: "Gmail", title: "Vercel", text: "Deployment ready: gt-api-bench (production) · 41s", time: ago(14), actions: [.init(id: "0", title: "Archive", input: false), .init(id: "1", title: "Reply", input: true)], silent: false, call: false),
        PhoneNotification(key: "n3", pkg: "com.grabtaxi.passenger", app: "Grab", title: "Your food is on the way", text: "Phở Thìn · arriving in 12 minutes", time: ago(33), actions: [], silent: false, call: false),
        PhoneNotification(key: "n4", pkg: "org.telegram.messenger", app: "Telegram", title: "Bittensor Builders", text: "Alex: new subnet registration cost dropped again", time: ago(47), actions: [.init(id: "0", title: "Reply", input: true)], silent: false, call: false),
        PhoneNotification(key: "n5", pkg: "com.samsung.android.calendar", app: "Calendar", title: "Weekly sync", text: "in 15 minutes · Google Meet", time: ago(70), actions: [], silent: false, call: false),
    ]
    d.icons = [
        "org.telegram.messenger": sampleAppIcon("T", NSColor(srgbRed: 0.16, green: 0.62, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.1, green: 0.5, blue: 0.85, alpha: 1)),
        "com.google.android.gm": sampleAppIcon("M", NSColor(srgbRed: 0.92, green: 0.26, blue: 0.21, alpha: 1), NSColor(srgbRed: 0.98, green: 0.6, blue: 0.2, alpha: 1)),
        "com.grabtaxi.passenger": sampleAppIcon("G", NSColor(srgbRed: 0.0, green: 0.69, blue: 0.31, alpha: 1), NSColor(srgbRed: 0.0, green: 0.55, blue: 0.28, alpha: 1)),
        "com.samsung.android.calendar": sampleAppIcon("31", NSColor(srgbRed: 0.29, green: 0.45, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.4, green: 0.3, blue: 0.95, alpha: 1)),
    ]
    d.calls = [
        CallEntry(id: "c1", number: "+84 28 3822 1111", name: "Mom", type: "missed", date: ago(25), duration: 0),
        CallEntry(id: "c2", number: "+1 415 555 0134", name: "Sam Okafor", type: "outgoing", date: ago(130), duration: 754),
        CallEntry(id: "c3", number: "+84 90 123 4567", name: "Mai Nguyen", type: "incoming", date: ago(60 * 20), duration: 312),
        CallEntry(id: "c4", number: "+84 24 7300 9999", name: nil, type: "declined", date: ago(60 * 26), duration: 0),
        CallEntry(id: "c5", number: "+65 8123 4567", name: "Jordan Lee", type: "incoming", date: ago(60 * 50), duration: 1860),
        CallEntry(id: "c6", number: "+84 93 555 0188", name: "Hà My", type: "outgoing", date: ago(60 * 75), duration: 95),
    ]
    for i in 0..<30 {
        let id = "p\(i)"
        let video = i % 7 == 3
        d.photos.append(PhotoItem(id: id, kind: video ? "video" : "image", name: "IMG_\(20261201 - i).jpg", date: ago(Double(i) * 190 + 5), w: 4000, h: 3000, size: 3_400_000, mime: "image/jpeg", duration: video ? 14_000 : nil))
        d.images["thumb-\(id)"] = samplePhoto(i, dir: photoDir)
    }
    d.files = [
        FsEntry(name: "Camera", dir: true, size: 1824, mtime: ago(5)),
        FsEntry(name: "Screenshots", dir: true, size: 311, mtime: ago(60 * 3)),
        FsEntry(name: "Tandem", dir: true, size: 4, mtime: ago(60 * 25)),
        FsEntry(name: "boarding-pass-SGN-SIN.pdf", dir: false, size: 248_112, mtime: ago(60 * 40)),
        FsEntry(name: "contract-v3-signed.pdf", dir: false, size: 1_204_331, mtime: ago(60 * 70)),
        FsEntry(name: "voice-memo-0412.m4a", dir: false, size: 3_912_004, mtime: ago(60 * 200)),
    ]
    if failedSend {
        d.messages["11"]?.append(SmsMessage(id: "a7", kind: "sms", address: "+84 90 123 4567", body: "Running 10 min late, order me the lemongrass tofu?", date: ago(1), box: 5, read: true, parts: nil))
    }
    if ringing { d.callState = CallState(state: "ringing", number: "+84 90 123 4567", name: "Mai Nguyen", incoming: true, since: Date()) }
    return d
  }
}

