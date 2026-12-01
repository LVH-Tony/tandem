import Foundation
import Network

public enum TransportKind: String, Sendable { case lan, relay }

/// A raw WebSocket-like pipe. All callbacks arrive on the main queue.
@MainActor
public protocol Transport: AnyObject {
    var kind: TransportKind { get }
    var onText: ((String) -> Void)? { get set }
    var onBinary: ((Data) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func sendText(_ s: String)
    func sendBinary(_ d: Data)
    func close()
}

// MARK: - LAN server (Network.framework WebSocket)

@MainActor
public final class LanServer {
    private var listener: NWListener?
    public var onConnection: ((LanConnection) -> Void)?
    public private(set) var port: UInt16
    public private(set) var isListening = false
    private let name: String

    public init(name: String, port: UInt16 = Pairing.port) {
        self.name = name
        self.port = port
    }

    public func start() throws {
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 8 << 20
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        l.service = NWListener.Service(name: name, type: "_tandem._tcp")
        l.newConnectionHandler = { [weak self] conn in
            DispatchQueue.main.async {
                guard let self else { conn.cancel(); return }
                let c = LanConnection(conn)
                self.onConnection?(c)
                c.start()
            }
        }
        l.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready: self?.isListening = true
                case .failed(let e):
                    Log.write("lan listener failed: \(e)")
                    self?.isListening = false
                    self?.restartLater()
                case .cancelled: self?.isListening = false
                default: break
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func restartLater() {
        listener?.cancel()
        listener = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in try? self?.start() }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }
}

@MainActor
public final class LanConnection: Transport {
    public let kind = TransportKind.lan
    public var onText: ((String) -> Void)?
    public var onBinary: ((Data) -> Void)?
    public var onClose: (() -> Void)?
    private let conn: NWConnection
    private var closed = false
    public var remote: String { "\(conn.endpoint)" }

    init(_ conn: NWConnection) { self.conn = conn }

    func start() {
        conn.stateUpdateHandler = { [weak self] st in
            DispatchQueue.main.async {
                switch st {
                case .failed, .cancelled: self?.finish()
                default: break
                }
            }
        }
        conn.start(queue: .main)
        receive()
    }

    private func receive() {
        conn.receiveMessage { [weak self] data, ctx, _, err in
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                if let err {
                    Log.write("lan recv error \(err)")
                    self.finish()
                    return
                }
                if let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                    switch meta.opcode {
                    case .text: if let d = data { self.onText?(String(decoding: d, as: UTF8.self)) }
                    case .binary: if let d = data { self.onBinary?(d) }
                    case .close: self.finish(); return
                    default: break
                    }
                } else if data == nil {
                    self.finish()
                    return
                }
                self.receive()
            }
        }
    }

    private func send(_ d: Data, _ op: NWProtocolWebSocket.Opcode) {
        guard !closed else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: op)
        let ctx = NWConnection.ContentContext(identifier: "m", metadata: [meta])
        conn.send(content: d, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    public func sendText(_ s: String) { send(Data(s.utf8), .text) }
    public func sendBinary(_ d: Data) { send(d, .binary) }

    public func close() {
        guard !closed else { return }
        conn.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        conn.cancel()
        onClose?()
    }
}

// MARK: - Relay client (URLSession WebSocket)

@MainActor
public final class RelayClient: Transport {
    public let kind = TransportKind.relay
    public var onText: ((String) -> Void)?
    public var onBinary: ((Data) -> Void)?
    public var onClose: (() -> Void)?
    public var onOpen: (() -> Void)?
    private var task: URLSessionWebSocketTask?
    private let session = URLSession(configuration: .default)
    private let url: URL
    private var generation = 0
    public private(set) var isOpen = false
    private var backoff: Double = 1
    private var stopped = false
    private var pingTimer: Timer?

    public init?(base: String, room: String, role: String) {
        var b = base
        if b.hasPrefix("https://") { b = "wss://" + b.dropFirst(8) } else if b.hasPrefix("http://") { b = "ws://" + b.dropFirst(7) }
        guard let u = URL(string: "\(b)/r/\(room)?role=\(role)") else { return nil }
        url = u
    }

    public func start() {
        stopped = false
        connect()
    }

    private func connect() {
        generation += 1
        let gen = generation
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 8 << 20
        task = t
        t.resume()
        // URLSession has no explicit open callback; a successful ping means open.
        t.sendPing { [weak self] err in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if err == nil {
                    self.isOpen = true
                    self.backoff = 1
                    self.onOpen?()
                    self.startPings()
                } else {
                    self.dropped(gen)
                }
            }
        }
        receive(gen)
    }

    private func startPings() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let t = self.task else { return }
                let gen = self.generation
                t.sendPing { err in
                    if err != nil { DispatchQueue.main.async { self.dropped(gen) } }
                }
            }
        }
    }

    private func receive(_ gen: Int) {
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(.string(let s)): self.onText?(s)
                case .success(.data(let d)): self.onBinary?(d)
                case .success: break
                case .failure:
                    self.dropped(gen)
                    return
                }
                self.receive(gen)
            }
        }
    }

    private func dropped(_ gen: Int) {
        guard gen == generation else { return }
        generation += 1
        let wasOpen = isOpen
        isOpen = false
        pingTimer?.invalidate()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if wasOpen { onClose?() }
        guard !stopped else { return }
        let delay = backoff
        backoff = min(backoff * 2, 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, self.task == nil else { return }
            self.connect()
        }
    }

    public func sendText(_ s: String) { task?.send(.string(s)) { _ in } }
    public func sendBinary(_ d: Data) { task?.send(.data(d)) { _ in } }

    public func close() {
        stopped = true
        dropped(generation)
    }
}

// MARK: - Logging

public enum Log {
    nonisolated(unsafe) public static var echo = false
    private static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Tandem")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tandem.log")
    }()
    private static let q = DispatchQueue(label: "tandem.log")

    public static func write(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        if echo { FileHandle.standardError.write(Data(line.utf8)) }
        q.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
