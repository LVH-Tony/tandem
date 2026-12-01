import CryptoKit
import Foundation

public struct TransferInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var size: Int64
    public var done: Int64
    public var incoming: Bool
    public var finished: Bool
    public var failed: String?
    public var url: URL?
    public var fraction: Double { size > 0 ? min(1, Double(done) / Double(size)) : (finished ? 1 : 0) }
}

/// Chunked file transfers in both directions with a small ack window.
/// A send succeeds only when the receiver confirms it verified and stored the file (`xfer.done`).
@MainActor
public final class Transfers {
    weak var link: PhoneLink?
    public static let chunk = 256 * 1024
    static let window = 16
    /// Files over the relay are capped (the relay is a free-tier pipe; LAN has no cap).
    public static let relayCap: Int64 = 200 * 1024 * 1024

    public private(set) var items: [String: TransferInfo] = [:]
    public var onChange: ((TransferInfo) -> Void)?
    /// A transfer the phone started on its own (shared file). Must move it to its final place and return
    /// that URL, or throw; the phone is told "saved" only after this succeeds.
    public var onIncomingFile: ((TransferInfo) throws -> URL)?

    private final class In {
        var handle: FileHandle
        let url: URL
        var hasher = SHA256()
        var nextSeq = 0
        var received: Int64 = 0
        var lastData = Date()
        let size: Int64
        let re: String?
        let purpose: String
        init(handle: FileHandle, url: URL, size: Int64, re: String?, purpose: String) {
            self.handle = handle; self.url = url; self.size = size; self.re = re; self.purpose = purpose
        }
    }

    private final class Out {
        var acked = -1
        var waiter: CheckedContinuation<Void, Error>?
        var doneWaiter: CheckedContinuation<Void, Error>?
        var result: Result<Void, Error>?
        var cancelled: String?
    }

    private var incoming: [String: In] = [:]
    private var outgoing: [String: Out] = [:]
    private var expecting: [String: (cont: CheckedContinuation<URL, Error>, progress: ((Double) -> Void)?)] = [:]
    private var expectingSince: [String: Date] = [:]
    private var watchdog: Timer?
    /// A transfer that gets no data for this long has stalled (a phone that left Wi-Fi sends no FIN).
    static let stallAfter: TimeInterval = 10

    init() {
        Self.pruneInbox()
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkStalls() }
        }
    }

    private func checkStalls() {
        let now = Date()
        for (xid, t) in incoming where now.timeIntervalSince(t.lastData) > Self.stallAfter {
            reply(["t": "xfer.cancel", "xid": .string(xid), "reason": "stalled"])
            fail(xid, "the phone stopped sending")
        }
        // A request whose transfer never started.
        let started = Set(incoming.values.compactMap(\.re))
        for (re, since) in expectingSince where !started.contains(re) && now.timeIntervalSince(since) > 25 {
            expectingSince[re] = nil
            if let e = expecting.removeValue(forKey: re) { e.cont.resume(throwing: TandemError.timeout) }
        }
        expectingSince = expectingSince.filter { expecting[$0.key] != nil }
    }

    public static var inbox: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-in", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Removes transfer folders older than six hours (originals opened for viewing, abandoned partials).
    static func pruneInbox() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        for u in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if m < cutoff { try? fm.removeItem(at: u) }
        }
    }

    /// Deletes a received temp file and its folder (callers that only viewed it).
    public static func discard(_ url: URL) {
        let dir = url.deletingLastPathComponent()
        guard dir.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    func expect(re: String, progress: ((Double) -> Void)?, timeout: Double, start: @escaping () -> Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            expecting[re] = (cont, progress)
            expectingSince[re] = Date()
            if !start() {
                expecting[re] = nil
                cont.resume(throwing: TandemError.notConnected)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if let e = self?.expecting.removeValue(forKey: re) { e.cont.resume(throwing: TandemError.timeout) }
            }
        }
    }

    /// An `err` reply to a request that would have been answered by a transfer.
    func failExpecting(re: String, _ why: String) -> Bool {
        guard let e = expecting.removeValue(forKey: re) else { return false }
        e.cont.resume(throwing: TandemError.remote(why))
        return true
    }

    /// The session dropped: fail everything in flight now instead of waiting for timeouts.
    func failAll(_ why: String = "phone disconnected") {
        for (xid, _) in incoming { fail(xid, why) }
        let ex = expecting
        expecting = [:]
        for e in ex.values { e.cont.resume(throwing: TandemError.notConnected) }
        for o in outgoing.values {
            o.cancelled = why
            if let w = o.waiter { o.waiter = nil; w.resume(throwing: TandemError.notConnected) }
            if let d = o.doneWaiter { o.doneWaiter = nil; d.resume(throwing: TandemError.notConnected) }
        }
    }

    private func reply(_ h: JSON) { link?.send(h) }

    func handle(_ f: Frame) {
        let xid = f["xid"]?.string ?? ""
        switch f.type {
        case "xfer.start":
            let rawName = f["name"]?.string ?? "file"
            let name = (rawName as NSString).lastPathComponent
            let size = f["size"]?.int64 ?? 0
            if link?.activeKind == .relay, size > Self.relayCap {
                reply(["t": "xfer.cancel", "xid": .string(xid), "reason": "too large for the internet relay (200 MB); use the same Wi-Fi"])
                if let re = f.re, let e = expecting.removeValue(forKey: re) { e.cont.resume(throwing: TandemError.remote("too large for the relay (200 MB). Connect on the same Wi-Fi.")) }
                return
            }
            let dir = Self.inbox.appendingPathComponent(xid, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name.isEmpty ? "file" : name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: url) else {
                reply(["t": "xfer.cancel", "xid": .string(xid), "reason": "Mac cannot write the file"])
                return
            }
            incoming[xid] = In(handle: h, url: url, size: size, re: f.re, purpose: f["purpose"]?.string ?? "file")
            let info = TransferInfo(id: xid, name: name, size: size, done: 0, incoming: true, finished: false, url: url)
            items[xid] = info
            onChange?(info)
        case "xfer.chunk":
            guard let t = incoming[xid] else { return }
            let seq = f["seq"]?.int ?? -1
            guard seq == t.nextSeq else {
                reply(["t": "xfer.cancel", "xid": .string(xid), "reason": "out of order"])
                fail(xid, "out of order chunk")
                return
            }
            t.received += Int64(f.body.count)
            t.lastData = Date()
            // Never take more than was declared (a buggy or hostile sender cannot fill the disk).
            guard t.received <= t.size + Int64(Self.chunk) else {
                reply(["t": "xfer.cancel", "xid": .string(xid), "reason": "more data than declared"])
                fail(xid, "more data than declared")
                return
            }
            t.handle.write(f.body)
            t.hasher.update(data: f.body)
            t.nextSeq += 1
            if var info = items[xid] {
                info.done = t.received
                items[xid] = info
                onChange?(info)
                if let re = t.re, let e = expecting[re] { e.progress?(info.fraction) }
            }
            if seq % 4 == 3 { reply(["t": "xfer.ack", "xid": .string(xid), "seq": .num(seq)]) }
        case "xfer.end":
            guard let t = incoming.removeValue(forKey: xid) else { return }
            reply(["t": "xfer.ack", "xid": .string(xid), "seq": .num(t.nextSeq - 1)])
            try? t.handle.close()
            let digest = t.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let want = f["sha256"]?.string ?? ""
            guard want.isEmpty || want == digest else {
                reply(["t": "xfer.done", "xid": .string(xid), "ok": false, "error": "checksum mismatch"])
                incoming[xid] = t
                fail(xid, "checksum mismatch")
                return
            }
            guard var info = items[xid] else { return }
            if let re = t.re, let e = expecting.removeValue(forKey: re) {
                reply(["t": "xfer.done", "xid": .string(xid), "ok": true])
                e.cont.resume(returning: t.url)
            } else {
                // A shared file: commit it to its final place first, then confirm (or report why not).
                do {
                    let final = try onIncomingFile?(info) ?? t.url
                    info.url = final
                    reply(["t": "xfer.done", "xid": .string(xid), "ok": true])
                } catch {
                    reply(["t": "xfer.done", "xid": .string(xid), "ok": false, "error": .string("Mac could not save it: \(error.localizedDescription)")])
                    Self.discard(t.url)
                    info.failed = "\(error)"
                    items[xid] = info
                    onChange?(info)
                    return
                }
            }
            info.finished = true
            info.done = info.size
            items[xid] = info
            onChange?(info)
        case "xfer.ack":
            guard let o = outgoing[xid] else { return }
            o.acked = max(o.acked, f["seq"]?.int ?? -1)
            if let w = o.waiter { o.waiter = nil; w.resume() }
        case "xfer.done":
            guard let o = outgoing[xid] else { return }
            let r: Result<Void, Error> = f["ok"]?.bool == true ? .success(()) : .failure(TandemError.remote(f["error"]?.string ?? "phone could not save it"))
            o.result = r
            if let d = o.doneWaiter { o.doneWaiter = nil; d.resume(with: r) }
        case "xfer.cancel":
            let why = f["reason"]?.string ?? "cancelled"
            if let o = outgoing[xid] {
                o.cancelled = why
                if let w = o.waiter { o.waiter = nil; w.resume(throwing: TandemError.remote(why)) }
                if let d = o.doneWaiter { o.doneWaiter = nil; d.resume(throwing: TandemError.remote(why)) }
            }
            fail(xid, why)
        default:
            break
        }
    }

    private func fail(_ xid: String, _ why: String) {
        if let t = incoming.removeValue(forKey: xid) {
            try? t.handle.close()
            Self.discard(t.url)
            if let re = t.re, let e = expecting.removeValue(forKey: re) { e.cont.resume(throwing: TandemError.remote(why)) }
        }
        if var info = items[xid] {
            info.failed = why
            items[xid] = info
            onChange?(info)
        }
    }

    /// Sends a file to the phone. Purpose "file" saves it to Downloads/Tandem on the phone.
    /// Returns only after the phone confirms the file is verified and stored.
    public func send(file url: URL, purpose: String = "file", extra: JSON = [:]) async throws {
        guard let link, link.isConnected else { throw TandemError.notConnected }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if link.activeKind == .relay, size > Self.relayCap {
            throw TandemError.remote("too large for the internet relay (200 MB). Connect on the same Wi-Fi to send it.")
        }
        let xid = "m" + String(UUID().uuidString.prefix(10))
        let o = Out()
        outgoing[xid] = o
        defer { outgoing[xid] = nil }
        var info = TransferInfo(id: xid, name: url.lastPathComponent, size: size, done: 0, incoming: false, finished: false, url: url)
        items[xid] = info
        onChange?(info)
        func failed(_ e: Error) -> Error {
            info.failed = "\(e)"
            items[xid] = info
            onChange?(info)
            return e
        }
        var start: [String: JSON] = ["t": "xfer.start", "xid": .string(xid), "name": .string(url.lastPathComponent),
                                     "size": .num(size), "purpose": .string(purpose), "mime": .string(Mime.of(url))]
        for (k, v) in extra.object ?? [:] { start[k] = v }
        link.send(.object(start))
        guard let h = try? FileHandle(forReadingFrom: url) else { throw failed(TandemError.remote("cannot read file")) }
        defer { try? h.close() }
        var hasher = SHA256()
        var seq = 0
        do {
            while true {
                if let why = o.cancelled { throw TandemError.remote(why) }
                let data = h.readData(ofLength: Self.chunk)
                if data.isEmpty { break }
                while seq - o.acked > Self.window {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                        o.waiter = c
                        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                            if let w = o.waiter { o.waiter = nil; w.resume(throwing: TandemError.timeout) }
                        }
                    }
                }
                hasher.update(data: data)
                guard link.send(["t": "xfer.chunk", "xid": .string(xid), "seq": .num(seq)], body: data) else {
                    throw TandemError.notConnected
                }
                seq += 1
                info.done += Int64(data.count)
                items[xid] = info
                onChange?(info)
                await Task.yield()
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            link.send(["t": "xfer.end", "xid": .string(xid), "sha256": .string(digest)])
            // Wait for the receiver to verify and store it.
            if let r = o.result { try r.get() } else {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    o.doneWaiter = c
                    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                        if let d = o.doneWaiter { o.doneWaiter = nil; d.resume(throwing: TandemError.timeout) }
                    }
                }
            }
        } catch {
            if o.cancelled == nil { link.send(["t": "xfer.cancel", "xid": .string(xid), "reason": .string("\(error)")]) }
            throw failed(error)
        }
        info.finished = true
        info.done = size
        items[xid] = info
        onChange?(info)
    }
}

public enum Mime {
    public static func of(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "zip": return "application/zip"
        case "apk": return "application/vnd.android.package-archive"
        default: return "application/octet-stream"
        }
    }

    public static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { break }
            hasher.update(data: d)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
