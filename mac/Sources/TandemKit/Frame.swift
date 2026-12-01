import Foundation

/// One decrypted message: a JSON header and an optional binary body.
public struct Frame: Sendable {
    public let header: JSON
    public let rawHeader: Data
    public let body: Data

    public var type: String { header["t"]?.string ?? "" }
    public var id: String? { header["id"]?.string }
    public var re: String? { header["re"]?.string }
    public subscript(key: String) -> JSON? { header[key] }

    public init(_ header: JSON, body: Data = Data()) {
        self.header = header
        self.rawHeader = (try? JSONEncoder().encode(header)) ?? Data("{}".utf8)
        self.body = body
    }

    init(header: JSON, raw: Data, body: Data) {
        self.header = header
        self.rawHeader = raw
        self.body = body
    }

    public func encode() -> Data {
        var out = Data()
        var len = UInt32(rawHeader.count).bigEndian
        out.append(Data(bytes: &len, count: 4))
        out.append(rawHeader)
        out.append(body)
        return out
    }

    public static func decode(_ data: Data) throws -> Frame {
        guard data.count >= 4 else { throw TandemError.badFrame("short plaintext") }
        let b = [UInt8](data.prefix(4))
        let len = Int(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        guard data.count >= 4 + len else { throw TandemError.badFrame("header length") }
        let start = data.startIndex
        let raw = Data(data[(start + 4)..<(start + 4 + len)])
        let header = try JSONDecoder().decode(JSON.self, from: raw)
        return Frame(header: header, raw: raw, body: Data(data[(start + 4 + len)...]))
    }

    /// Decode the header as a typed model.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: rawHeader)
    }
}
