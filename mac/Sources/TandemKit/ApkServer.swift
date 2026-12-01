import Foundation
import Network

/// Serves the bundled Android app over the LAN while the pairing screen offers it, so the phone can
/// download it by scanning a QR code. One file, GET only, stopped as soon as the screen goes away.
@MainActor
public final class ApkServer {
    public static let port: UInt16 = 47380
    private var listener: NWListener?
    public let file: URL

    public init?(file: URL? = Bundle.main.url(forResource: "Tandem", withExtension: "apk")) {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        self.file = file
    }

    public var urls: [String] { NetInfo.localIPv4().map { "http://\($0):\(Self.port)/Tandem.apk" } }

    public func start() {
        guard listener == nil, let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        let file = self.file
        l.newConnectionHandler = { conn in
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let req = String(decoding: data ?? Data(), as: UTF8.self)
                guard req.hasPrefix("GET /Tandem.apk"), let h = try? FileHandle(forReadingFrom: file) else {
                    conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                              completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.android.package-archive\r\nContent-Length: \(size)\r\n"
                    + "Content-Disposition: attachment; filename=\"Tandem.apk\"\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in Self.pump(h, conn) })
            }
        }
        l.start(queue: .global())
        listener = l
    }

    nonisolated private static func pump(_ h: FileHandle, _ conn: NWConnection) {
        let chunk = h.readData(ofLength: 256 * 1024)
        if chunk.isEmpty {
            try? h.close()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        conn.send(content: chunk, completion: .contentProcessed { err in
            if err != nil { try? h.close(); conn.cancel() } else { pump(h, conn) }
        })
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }
}
