import Foundation
import TandemKit

// Checks the Swift side against protocol/vectors.json and the planted tamper cases.
var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "ok   \(name)" : "FAIL \(name)")
    if !ok { failures += 1 }
}

let here = URL(fileURLWithPath: #filePath)
let vectorsURL = here.deletingLastPathComponent().appendingPathComponent("../../../protocol/vectors.json").standardized
let v = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: vectorsURL))
func b(_ k: String) -> Data { Data(base64Encoded: v[k]!.string!)! }

let secret = b("secret")
check(TandemCrypto.roomId(secret: secret) == v["roomId"]!.string!, "roomId matches vector")
check(TandemCrypto.authKey(secret: secret) == b("authKey"), "authKey matches vector")
let keys = TandemCrypto.sessionKeys(secret: secret, phoneNonce: b("phoneNonce"), macNonce: b("macNonce"))
check(keys.p2m == b("p2m"), "p2m key matches vector")
check(keys.m2p == b("m2p"), "m2p key matches vector")
check(TandemCrypto.proof(authKey: b("authKey"), role: "phone", nonce: b("phoneNonce")) == b("proofPhone"), "phone proof matches")
check(TandemCrypto.proof(authKey: b("authKey"), role: "mac", nonce: b("macNonce")) == b("proofMac"), "mac proof matches")

// Decrypt the Python-made frames as the Mac (receiving p2m).
var macSide = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
for fr in v["framesP2M"]!.array! {
    let ct = Data(base64Encoded: fr["ciphertext"]!.string!)!
    let pt = Data(base64Encoded: fr["plaintext"]!.string!)!
    let got = try? macSide.open(ct)
    check(got == pt, "decrypt vector frame \(fr["counter"]!.int!)")
}
// Encrypt as the phone and compare byte for byte.
var phoneSide = SessionCrypto(sendKey: keys.p2m, recvKey: keys.m2p)
for fr in v["framesP2M"]!.array! {
    let pt = Data(base64Encoded: fr["plaintext"]!.string!)!
    check((try? phoneSide.seal(pt)) == Data(base64Encoded: fr["ciphertext"]!.string!)!, "encrypt matches vector \(fr["counter"]!.int!)")
}

// Planted cases.
do {
    var a = SessionCrypto(sendKey: keys.p2m, recvKey: keys.m2p)
    var bSide = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
    var wire = try a.seal(Frame(["t": "clip", "text": "hello"]).encode())
    wire[wire.count / 2] ^= 0x01
    check((try? bSide.open(wire)) == nil, "tampered frame rejected")
    var c = SessionCrypto(sendKey: keys.p2m, recvKey: keys.m2p)
    var d = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
    let w0 = try c.seal(Data("one".utf8))
    _ = try d.open(w0)
    check((try? d.open(w0)) == nil, "replayed frame rejected")
    let wrong = TandemCrypto.sessionKeys(secret: TandemCrypto.random(32), phoneNonce: b("phoneNonce"), macNonce: b("macNonce"))
    var e = SessionCrypto(sendKey: wrong.p2m, recvKey: wrong.m2p)
    var f = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
    check((try? f.open(try e.seal(Data("x".utf8)))) == nil, "wrong secret cannot talk")
    let otherProof = TandemCrypto.proof(authKey: TandemCrypto.authKey(secret: TandemCrypto.random(32)), role: "phone", nonce: b("phoneNonce"))
    check(otherProof != b("proofPhone"), "wrong secret gives wrong hello proof")
}

// Round trips across sizes.
do {
    var a = SessionCrypto(sendKey: keys.p2m, recvKey: keys.m2p)
    var z = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
    var ok = true
    for size in [0, 1, 15, 16, 17, 1000, 65536, 262144, 1 << 20] {
        let body = TandemCrypto.random(size)
        let f = Frame(["t": "xfer.chunk", "xid": "x", "seq": .num(size)], body: body)
        let out = try Frame.decode(try z.open(try a.seal(f.encode())))
        if out.body != body || out.type != "xfer.chunk" || out["seq"]?.int != size { ok = false }
    }
    check(ok, "frame round trip 0..1MiB")
}

// Pairing link round trip.
do {
    let p = Pairing.new(macName: "Tony's MacBook", relayURL: "https://relay.example")
    let link = p.link(hosts: ["192.168.1.5"])
    let comps = URLComponents(string: link)!
    let s = comps.queryItems!.first { $0.name == "s" }!.value!
    check(Data(base64URL: s) == p.secret, "pairing link carries the secret")
}

print(failures == 0 ? "\nall passed" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
