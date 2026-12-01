import CryptoKit
import Foundation

public enum TandemCrypto {
    public static let salt = Data("tandem-v1".utf8)

    public static func hkdf(_ ikm: Data, salt: Data, info: String, count: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: Data(info.utf8), outputByteCount: count)
        return key.withUnsafeBytes { Data($0) }
    }

    public static func roomId(secret: Data) -> String {
        hkdf(secret, salt: salt, info: "room", count: 16).map { String(format: "%02x", $0) }.joined()
    }

    public static func authKey(secret: Data) -> Data { hkdf(secret, salt: salt, info: "auth", count: 32) }

    public static func proof(authKey: Data, role: String, nonce: Data) -> Data {
        var msg = Data("hello|\(role)|".utf8)
        msg.append(nonce)
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: authKey))
        return Data(mac)
    }

    public static func sessionKeys(secret: Data, phoneNonce: Data, macNonce: Data) -> (p2m: Data, m2p: Data) {
        let s = phoneNonce + macNonce
        return (hkdf(secret, salt: s, info: "p2m", count: 32), hkdf(secret, salt: s, info: "m2p", count: 32))
    }

    public static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }

    static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var n = Data(count: 4)
        var be = counter.bigEndian
        n.append(Data(bytes: &be, count: 8))
        return try! ChaChaPoly.Nonce(data: n)
    }
}

public enum TandemError: Error, CustomStringConvertible {
    case badFrame(String)
    case auth(String)
    case timeout
    case notConnected
    case remote(String)

    public var description: String {
        switch self {
        case .badFrame(let s): return "bad frame: \(s)"
        case .auth(let s): return "auth failed: \(s)"
        case .timeout: return "timed out"
        case .notConnected: return "phone not connected"
        case .remote(let s): return s
        }
    }
}

/// Per-session AEAD state. One key and counter per direction.
public struct SessionCrypto: Sendable {
    let sendKey: SymmetricKey
    let recvKey: SymmetricKey
    public private(set) var sendCounter: UInt64 = 0
    public private(set) var recvCounter: UInt64 = 0

    public init(sendKey: Data, recvKey: Data) {
        self.sendKey = SymmetricKey(data: sendKey)
        self.recvKey = SymmetricKey(data: recvKey)
    }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: TandemCrypto.nonce(sendCounter))
        sendCounter += 1
        return box.ciphertext + box.tag
    }

    public mutating func open(_ wire: Data) throws -> Data {
        guard wire.count >= 16 else { throw TandemError.badFrame("short") }
        let ct = wire.prefix(wire.count - 16)
        let tag = wire.suffix(16)
        let box = try ChaChaPoly.SealedBox(nonce: TandemCrypto.nonce(recvCounter), ciphertext: ct, tag: tag)
        let pt: Data
        do { pt = try ChaChaPoly.open(box, using: recvKey) } catch { throw TandemError.auth("frame tag") }
        recvCounter += 1
        return pt
    }
}
