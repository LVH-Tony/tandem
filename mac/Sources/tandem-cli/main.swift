import Foundation
import TandemKit

// Headless Mac side used by the end-to-end tests.
//   tandem-cli serve [--store FILE] [--port N] [--no-lan] [--no-relay] [--relay URL] [--new] [--host H]
// Prints JSON lines on stdout: {"ev":"link",...}, {"ev":"state",...}, {"ev":"frame",...}, {"ev":"reply",...}
// Reads JSON lines on stdin:
//   {"cmd":"send","h":{...}}            fire and forget
//   {"cmd":"req","tag":"x","h":{...}}   request, prints {"ev":"reply","tag":"x",...}
//   {"cmd":"file","tag":"x","path":"/f"}  send a file to the phone
//   {"cmd":"getfile","tag":"x","h":{...}} request a transfer, prints path + sha256
//   {"cmd":"quit"}

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())
if args.first == "apk", args.count > 1 {
    // tandem-cli apk <file>: serve it the way the pairing screen does (test hook)
    MainActivator.serveApk(URL(fileURLWithPath: args[1]))
}
guard args.first == "serve" else {
    print("usage: tandem-cli serve [--store FILE] [--port N] [--no-lan] [--no-relay] [--relay URL] [--new] [--host H]")
    exit(2)
}
args.removeFirst()
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let store = opt("--store").map { URL(fileURLWithPath: $0) } ?? Pairing.storeURL
let port = opt("--port").flatMap { UInt16($0) } ?? Pairing.port
let hosts = args.enumerated().filter { $0.element == "--host" }.compactMap { args.indices.contains($0.offset + 1) ? args[$0.offset + 1] : nil }

func emit(_ j: JSON) { print(j.description) }

func frameJSON(_ f: Frame) -> JSON {
    var o = f.header.object ?? [:]
    o["_bodyLen"] = .num(f.body.count)
    return .object(o)
}

MainActor.assumeIsolated {
    Log.echo = ProcessInfo.processInfo.environment["TANDEM_LOG"] != nil
    let link = PhoneLink(macName: "Tandem Test Mac", storeURL: store, port: port)
    link.useLan = !args.contains("--no-lan")
    link.useRelay = !args.contains("--no-relay")
    if args.contains("--new") || link.pairing == nil {
        link.newPairing(relayURL: opt("--relay"))
    } else if let r = opt("--relay"), link.pairing?.relayURL != r {
        link.newPairing(relayURL: r)
    }
    link.onState = { s in emit(["ev": "state", "state": .string("\(s)")]) }
    link.onFrame = { f in emit(["ev": "frame", "f": frameJSON(f)]) }
    link.transfers.onIncomingFile = { info in
        emit(["ev": "file", "name": .string(info.name), "path": .str(info.url?.path), "sha256": .str(info.url.flatMap(Mime.sha256(of:)))])
        if ProcessInfo.processInfo.environment["TANDEM_FAIL_SAVE"] != nil { throw TandemError.remote("disk full (test)") }
        return info.url!
    }
    link.start()
    emit(["ev": "link", "link": .str(link.pairingLink(extraHosts: hosts)), "room": .str(link.pairing?.roomId)])

    let stdinQ = DispatchQueue(label: "stdin")
    stdinQ.async {
        while let line = readLine() {
            guard let j = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else { continue }
            DispatchQueue.main.async {
                let tag = j["tag"] ?? .null
                switch j["cmd"]?.string {
                case "send":
                    emit(["ev": "sent", "tag": tag, "ok": .bool(link.send(j["h"] ?? [:]))])
                case "req":
                    Task { @MainActor in
                        do {
                            let f = try await link.request(j["h"] ?? [:], timeout: j["timeout"]?.double ?? 20)
                            emit(["ev": "reply", "tag": tag, "f": frameJSON(f), "bodySha": .string(f.body.isEmpty ? "" : sha(f.body))])
                        } catch { emit(["ev": "reply", "tag": tag, "error": .string("\(error)")]) }
                    }
                case "file":
                    Task { @MainActor in
                        do {
                            try await link.transfers.send(file: URL(fileURLWithPath: j["path"]?.string ?? ""), purpose: j["purpose"]?.string ?? "file")
                            emit(["ev": "reply", "tag": tag, "ok": true])
                        } catch { emit(["ev": "reply", "tag": tag, "error": .string("\(error)")]) }
                    }
                case "getfile":
                    Task { @MainActor in
                        do {
                            let u = try await link.requestFile(j["h"] ?? [:], timeout: j["timeout"]?.double ?? 120)
                            emit(["ev": "reply", "tag": tag, "path": .string(u.path), "sha256": .str(Mime.sha256(of: u))])
                        } catch { emit(["ev": "reply", "tag": tag, "error": .string("\(error)")]) }
                    }
                case "state":
                    emit(["ev": "reply", "tag": tag, "state": .string("\(link.state)"), "phone": .str(link.phoneName)])
                case "quit":
                    exit(0)
                default:
                    emit(["ev": "error", "msg": "unknown cmd"])
                }
            }
        }
        exit(0)
    }
}

import CryptoKit
func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

dispatchMain()

enum MainActivator {
    static func serveApk(_ u: URL) -> Never {
        MainActor.assumeIsolated {
            guard let s = ApkServer(file: u) else { print("no such file"); exit(1) }
            s.start()
            print(s.urls.first ?? "no address")
        }
        dispatchMain()
    }
}
