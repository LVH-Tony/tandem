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
@MainActor
public final class Transfers {
    weak var link: PhoneLink?
    public static let chunk = 256 * 1024
    static let window = 16

    public private(set) var items: [String: TransferInfo] = [:]
    public var onChange: ((TransferInfo) -> Void)?
    /// A transfer the phone started on its own (shared file). Return where to keep it.
    public var onIncomingFile: ((TransferInfo) -> Void)?

    private final class In {
        var handle: FileHandle
        let url: URL
        var hasher = SHA256()
        var nextSeq = 0
        let re: String?
        let purpose: String
        init(handle: FileHandle, url: URL, re: String?, purpose: String) {
            self.handle = handle; self.url = url; self.re = re; self.purpose = purpose
        }
    }

    private final class Out {
        var acked = -1
        var waiter: CheckedContinuation<Void, Error>?
        var cancelled = false
    }

    private var incoming: [String: In] = [:]
    private var outgoing: [String: Out] = [:]
    private var expecting: [String: (cont: CheckedContinuation<URL, Error>, progress: ((Double) -> Void)?)] = [:]

    public static var inbox: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-in", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func expect(re: String, progress: ((Double) -> Void)?, timeout: Double, start: @escaping () -> Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            expecting[re] = (cont, progress)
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

    func handle(_ f: Frame) {
        let xid = f["xid"]?.string ?? ""
        switch f.type {
        case "xfer.start":
            let rawName = f["name"]?.string ?? "file"
            let name = (rawName as NSString).lastPathComponent
            let dir = Self.inbox.appendingPathComponent(xid, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name.isEmpty ? "file" : name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            incoming[xid] = In(handle: h, url: url, re: f.re, purpose: f["purpose"]?.string ?? "file")
            let info = TransferInfo(id: xid, name: name, size: f["size"]?.int64 ?? 0, done: 0, incoming: true, finished: false, url: url)
            items[xid] = info
            onChange?(info)
            if let re = f.re, expecting[re] == nil, f["purpose"]?.string != "file" {
                // Nobody waits for it any more (timed out). Still accept so the phone is not stuck.
            }
        case "xfer.chunk":
            guard let t = incoming[xid] else { return }
            let seq = f["seq"]?.int ?? -1
            guard seq == t.nextSeq else {
                fail(xid, "out of order chunk")
                return
            }
            t.handle.write(f.body)
            t.hasher.update(data: f.body)
            t.nextSeq += 1
            if var info = items[xid] {
                info.done += Int64(f.body.count)
                items[xid] = info
                onChange?(info)
                if let re = t.re, let e = expecting[re] { e.progress?(info.fraction) }
            }
            if seq % 4 == 3 { link?.send(["t": "xfer.ack", "xid": .string(xid), "seq": .num(seq)]) }
        case "xfer.end":
            guard let t = incoming.removeValue(forKey: xid) else { return }
            link?.send(["t": "xfer.ack", "xid": .string(xid), "seq": .num(t.nextSeq - 1)])
            try? t.handle.close()
            let digest = t.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let want = f["sha256"]?.string ?? ""
            guard want.isEmpty || want == digest else {
                fail(xid, "checksum mismatch")
                return
            }
            if var info = items[xid] {
                info.finished = true
                info.done = info.size
                items[xid] = info
                onChange?(info)
                if let re = t.re, let e = expecting.removeValue(forKey: re) {
                    e.cont.resume(returning: t.url)
                } else {
                    onIncomingFile?(info)
                }
            }
        case "xfer.ack":
            guard let o = outgoing[xid] else { return }
            o.acked = max(o.acked, f["seq"]?.int ?? -1)
            if let w = o.waiter { o.waiter = nil; w.resume() }
        case "xfer.cancel":
            if let o = outgoing[xid] {
                o.cancelled = true
                if let w = o.waiter { o.waiter = nil; w.resume(throwing: TandemError.remote(f["reason"]?.string ?? "cancelled")) }
            }
            fail(xid, f["reason"]?.string ?? "cancelled")
        default:
            break
        }
    }

    private func fail(_ xid: String, _ why: String) {
        if let t = incoming.removeValue(forKey: xid) {
            try? t.handle.close()
            if let re = t.re, let e = expecting.removeValue(forKey: re) { e.cont.resume(throwing: TandemError.remote(why)) }
        }
        if var info = items[xid] {
            info.failed = why
            items[xid] = info
            onChange?(info)
        }
    }

    /// Sends a file to the phone. Purpose "file" saves it to Downloads/Tandem on the phone.
    public func send(file url: URL, purpose: String = "file", extra: JSON = [:]) async throws {
        guard let link, link.isConnected else { throw TandemError.notConnected }
        let xid = "m" + String(UUID().uuidString.prefix(10))
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let o = Out()
        outgoing[xid] = o
        defer { outgoing[xid] = nil }
        var info = TransferInfo(id: xid, name: url.lastPathComponent, size: size, done: 0, incoming: false, finished: false, url: url)
        items[xid] = info
        onChange?(info)
        var start: [String: JSON] = ["t": "xfer.start", "xid": .string(xid), "name": .string(url.lastPathComponent),
                                     "size": .num(size), "purpose": .string(purpose), "mime": .string(Mime.of(url))]
        for (k, v) in extra.object ?? [:] { start[k] = v }
        link.send(.object(start))
        guard let h = try? FileHandle(forReadingFrom: url) else { throw TandemError.remote("cannot read file") }
        defer { try? h.close() }
        var hasher = SHA256()
        var seq = 0
        while true {
            if o.cancelled { throw TandemError.remote("cancelled") }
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
        info.finished = true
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
