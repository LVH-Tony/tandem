import CryptoKit
import Foundation

public enum LinkState: Equatable, Sendable {
    case unpaired
    case waiting          // paired, phone not connected
    case connected(TransportKind)

    public var isConnected: Bool { if case .connected = self { return true }; return false }
}

/// One transport plus its handshake/session state.
@MainActor
final class Channel {
    let transport: Transport
    var crypto: SessionCrypto?
    var peerName: String?
    var readyAt: Date?
    init(_ t: Transport) { transport = t }
    var kind: TransportKind { transport.kind }
}

/// The Mac side of the link. Owns the LAN server, the relay socket, sessions, requests and transfers.
@MainActor
public final class PhoneLink {
    public private(set) var pairing: Pairing?
    public private(set) var state: LinkState = .unpaired { didSet { if state != oldValue { onState?(state) } } }
    public var onState: ((LinkState) -> Void)?
    /// Every decrypted frame that is not an answer to a pending request.
    public var onFrame: ((Frame) -> Void)?
    public let transfers = Transfers()

    private var server: LanServer?
    private var relay: RelayClient?
    private var channels: [ObjectIdentifier: Channel] = [:]
    private var active: Channel?
    private var pending: [String: CheckedContinuation<Frame, Error>] = [:]
    private var pingTimer: Timer?
    private var lastRx = Date()
    public var macName: String
    public var storeURL: URL
    public var port: UInt16
    /// Tests can disable one path.
    public var useLan = true
    public var useRelay = true

    public init(macName: String = Host.current().localizedName ?? "Mac", storeURL: URL = Pairing.storeURL, port: UInt16 = Pairing.port) {
        self.macName = macName
        self.storeURL = storeURL
        self.port = port
        pairing = Pairing.load(from: storeURL)
        state = pairing == nil ? .unpaired : .waiting
        transfers.link = self
    }

    // MARK: lifecycle

    public func start() {
        if useLan && server == nil {
            let s = LanServer(name: macName, port: port)
            s.onConnection = { [weak self] c in self?.attach(c) }
            do { try s.start() } catch { Log.write("lan start failed \(error)") }
            server = s
        }
        restartRelay()
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.heartbeat() }
        }
    }

    private func restartRelay() {
        relay?.close()
        relay = nil
        guard useRelay, let p = pairing, let r = RelayClient(base: p.relayURL, room: p.roomId, role: "mac") else { return }
        relay = r
        attach(r)
        r.start()
    }

    /// Makes a fresh pairing (forgets the old phone) and returns the link for the QR code.
    @discardableResult
    public func newPairing(relayURL: String? = nil) -> Pairing {
        let p = Pairing.new(macName: macName, relayURL: relayURL ?? pairing?.relayURL ?? Pairing.defaultRelay)
        p.save(to: storeURL)
        pairing = p
        dropAll()
        state = .waiting
        restartRelay()
        return p
    }

    /// Re-reads the pairing file (used by previews and tests).
    public func reload() { pairing = Pairing.load(from: storeURL) }

    public func unpair() {
        Pairing.clear(at: storeURL)
        pairing = nil
        dropAll()
        relay?.close()
        relay = nil
        state = .unpaired
    }

    public func pairingLink(extraHosts: [String] = []) -> String? {
        pairing?.link(hosts: extraHosts + NetInfo.localIPv4(), port: port)
    }

    private func dropAll() {
        for c in channels.values where c.kind == .lan { c.transport.close() }
        channels = channels.filter { $0.value.kind == .relay }
        for c in channels.values { c.crypto = nil }
        let had = active != nil
        active = nil
        if had { failPending() }
    }

    // MARK: channels + handshake

    private func attach(_ t: Transport) {
        let ch = Channel(t)
        let key = ObjectIdentifier(t)
        channels[key] = ch
        t.onText = { [weak self, weak ch] s in
            guard let self, let ch else { return }
            self.handleText(s, ch)
        }
        t.onBinary = { [weak self, weak ch] d in
            guard let self, let ch else { return }
            self.handleBinary(d, ch)
        }
        t.onClose = { [weak self, weak ch] in
            guard let self, let ch else { return }
            ch.crypto = nil
            if ch.kind == .lan { self.channels[key] = nil }
            if self.active === ch { self.pickActive() }
        }
    }

    private func handleText(_ s: String, _ ch: Channel) {
        guard let d = s.data(using: .utf8), let j = try? JSONDecoder().decode(JSON.self, from: d) else { return }
        switch j["t"]?.string {
        case "peer":
            if j["state"]?.string == "left" {
                ch.crypto = nil
                if active === ch { pickActive() }
            }
        case "hello":
            handleHello(j, ch)
        default:
            break
        }
    }

    private func handleHello(_ j: JSON, _ ch: Channel) {
        guard let p = pairing else { ch.transport.close(); return }
        guard j["role"]?.string == "phone",
              let nonceS = j["nonce"]?.string, let phoneNonce = Data(base64Encoded: nonceS), phoneNonce.count == 16,
              let proofS = j["proof"]?.string, let proof = Data(base64Encoded: proofS)
        else { Log.write("bad hello"); if ch.kind == .lan { ch.transport.close() }; return }
        let expect = TandemCrypto.proof(authKey: p.authKey, role: "phone", nonce: phoneNonce)
        guard expect == proof else {
            Log.write("hello proof mismatch from \(ch.kind)")
            if ch.kind == .lan { ch.transport.close() }
            return
        }
        let macNonce = TandemCrypto.random(16)
        let keys = TandemCrypto.sessionKeys(secret: p.secret, phoneNonce: phoneNonce, macNonce: macNonce)
        // No names in the plaintext hello: the relay would see them. Names go in the first encrypted frame ("hi").
        let reply: JSON = [
            "t": "hello", "v": 1, "role": "mac",
            "nonce": .string(macNonce.base64EncodedString()),
            "echo": .string(nonceS),
            "proof": .string(TandemCrypto.proof(authKey: p.authKey, role: "mac", nonce: macNonce).base64EncodedString()),
        ]
        ch.transport.sendText(reply.description)
        ch.crypto = SessionCrypto(sendKey: keys.m2p, recvKey: keys.p2m)
        ch.peerName = pairing?.phoneName
        ch.readyAt = Date()
        if pairing?.pairedAt == nil {
            pairing?.pairedAt = Date()
            pairing?.save(to: storeURL)
        }
        if let wire = try? ch.crypto!.seal(Frame(["t": "hi", "name": .string(macName)]).encode()) { ch.transport.sendBinary(wire) }
        Log.write("session ready over \(ch.kind)")
        lastRx = Date()
        pickActive(prefer: ch)
    }

    private func pickActive(prefer: Channel? = nil) {
        let ready = channels.values.filter { $0.crypto != nil }
        let lan = ready.filter { $0.kind == .lan }.max { ($0.readyAt ?? .distantPast) < ($1.readyAt ?? .distantPast) }
        let next: Channel? = lan ?? prefer.flatMap { $0.crypto != nil ? $0 : nil } ?? ready.first
        let previous = active
        let changed = previous !== next
        active = next
        if let a = active { state = .connected(a.kind) } else { state = pairing == nil ? .unpaired : .waiting }
        // Requests and transfers in flight belong to the old session: fail them now, not at their timeouts.
        if changed, previous != nil { failPending() }
        if changed, active != nil { onFrame?(Frame(["t": "_connected"])) }
        // Old LAN sessions superseded by a newer one get closed.
        for c in channels.values where c.kind == .lan && c !== active && c.crypto != nil && (c.readyAt ?? .distantPast) < (active?.readyAt ?? .distantPast) {
            c.transport.close()
        }
    }

    private func handleBinary(_ d: Data, _ ch: Channel) {
        guard ch.crypto != nil else { return }
        let frame: Frame
        do {
            let pt = try ch.crypto!.open(d)
            frame = try Frame.decode(pt)
        } catch {
            Log.write("dropping session (\(ch.kind)): \(error)")
            ch.crypto = nil
            if ch.kind == .lan { ch.transport.close() }
            if active === ch { pickActive() }
            return
        }
        lastRx = Date()
        if ch !== active, ch.kind == .lan { pickActive(prefer: ch) }
        dispatch(frame, from: ch)
    }

    private func dispatch(_ f: Frame, from ch: Channel? = nil) {
        switch f.type {
        case "hi":
            if let name = f["name"]?.string, !name.isEmpty {
                ch?.peerName = name
                if pairing?.phoneName != name { pairing?.phoneName = name; pairing?.save(to: storeURL) }
            }
            return
        case "ping":
            send(["t": "pong"])
            return
        case "pong":
            return
        default:
            break
        }
        if f.type.hasPrefix("xfer.") {
            transfers.handle(f)
            return
        }
        if f.type == "err", let re = f.re, transfers.failExpecting(re: re, f["msg"]?.string ?? "error") { return }
        if let re = f.re, let c = pending.removeValue(forKey: re) {
            if f.type == "err" { c.resume(throwing: TandemError.remote(f["msg"]?.string ?? "error")) } else { c.resume(returning: f) }
            return
        }
        onFrame?(f)
    }

    private func heartbeat() {
        guard active != nil else { return }
        if Date().timeIntervalSince(lastRx) > 35 {
            Log.write("link silent for 35s, dropping session")
            if let a = active {
                a.crypto = nil
                if a.kind == .lan { a.transport.close() }
            }
            pickActive()
            return
        }
        send(["t": "ping"])
    }

    private func failPending() {
        let p = pending
        pending = [:]
        for c in p.values { c.resume(throwing: TandemError.notConnected) }
        transfers.failAll()
    }

    // MARK: sending

    public var isConnected: Bool { active != nil }
    public var activeKind: TransportKind? { active?.kind }
    public var phoneName: String? { active?.peerName ?? pairing?.phoneName }

    @discardableResult
    public func send(_ header: JSON, body: Data = Data()) -> Bool {
        guard let a = active, a.crypto != nil else { return false }
        do {
            let wire = try a.crypto!.seal(Frame(header, body: body).encode())
            a.transport.sendBinary(wire)
            return true
        } catch {
            Log.write("seal failed \(error)")
            return false
        }
    }

    public func request(_ header: JSON, body: Data = Data(), timeout: Double = 20) async throws -> Frame {
        guard isConnected else { throw TandemError.notConnected }
        let id = String(UUID().uuidString.prefix(8))
        var h = header.object ?? [:]
        h["id"] = .string(id)
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            if !send(.object(h), body: body) {
                pending[id] = nil
                cont.resume(throwing: TandemError.notConnected)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if let c = self?.pending.removeValue(forKey: id) { c.resume(throwing: TandemError.timeout) }
            }
        }
    }

    /// Asks for something answered by a transfer (photo.full.req, fs.get) and waits for the file.
    public func requestFile(_ header: JSON, progress: ((Double) -> Void)? = nil, timeout: Double = 600) async throws -> URL {
        guard isConnected else { throw TandemError.notConnected }
        let id = String(UUID().uuidString.prefix(8))
        var h = header.object ?? [:]
        h["id"] = .string(id)
        return try await transfers.expect(re: id, progress: progress, timeout: timeout) {
            self.send(.object(h))
        }
    }
}
