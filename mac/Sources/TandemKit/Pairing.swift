import Foundation

public struct Pairing: Codable, Sendable, Equatable {
    public var secret: Data
    public var macName: String
    public var relayURL: String
    public var phoneName: String?
    public var pairedAt: Date?

    public var roomId: String { TandemCrypto.roomId(secret: secret) }
    public var authKey: Data { TandemCrypto.authKey(secret: secret) }

    /// The shared public relay. Self-hosters set their own in Settings (stored as "relayURL").
    public static let builtInRelay = "https://tandem-relay.html-casino.workers.dev"
    public static var defaultRelay: String {
        let custom = UserDefaults.standard.string(forKey: "relayURL")?.trimmingCharacters(in: .whitespaces) ?? ""
        return custom.isEmpty ? builtInRelay : custom
    }
    public static let port: UInt16 = 47390

    public static func new(macName: String, relayURL: String = Pairing.defaultRelay) -> Pairing {
        Pairing(secret: TandemCrypto.random(32), macName: macName, relayURL: relayURL)
    }

    public func link(hosts: [String], port: UInt16 = Pairing.port) -> String {
        var c = URLComponents()
        c.scheme = "tandem"
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "s", value: secret.base64URL),
            URLQueryItem(name: "n", value: macName),
            URLQueryItem(name: "h", value: hosts.joined(separator: ",")),
            URLQueryItem(name: "p", value: String(port)),
            URLQueryItem(name: "r", value: relayURL),
        ]
        return c.string ?? ""
    }

    // MARK: storage

    public static var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tandem", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pairing.json")
    }

    public static func load(from url: URL = storeURL) -> Pairing? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: d)
    }

    public func save(to url: URL = storeURL) {
        guard let d = try? JSONEncoder().encode(self) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func clear(at url: URL = storeURL) { try? FileManager.default.removeItem(at: url) }
}

public extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        self.init(base64Encoded: t)
    }
}

public enum NetInfo {
    /// IPv4 addresses of active non-loopback interfaces, Wi-Fi/Ethernet first.
    public static func localIPv4() -> [String] {
        var out: [(String, String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if ip.hasPrefix("169.254") { continue }
            out.append((name, ip))
        }
        return out.sorted { a, b in
            let rank = { (n: String) -> Int in n.hasPrefix("en") ? 0 : (n.hasPrefix("utun") || n.hasPrefix("wt") ? 2 : 1) }
            return rank(a.0) < rank(b.0)
        }.map { $0.1 }
    }
}
