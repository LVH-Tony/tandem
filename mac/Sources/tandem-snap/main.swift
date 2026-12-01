import AppKit
import SwiftUI
import TandemKit
import TandemUI

// Renders the Mac UI with sample data to PNGs: tandem-snap <outdir> [photosDir]
// Uses an offscreen window + cacheDisplay, so it needs no screen-recording permission.

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "shots")
let photoDir = args.count > 2 ? URL(fileURLWithPath: args[2]) : nil
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

@MainActor
func render<V: View>(_ view: V, size: CGSize, name: String, dark: Bool) {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    let win = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    win.contentView = host
    win.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    win.orderFrontRegardless()
    for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    host.layoutSubtreeIfNeeded()
    host.display()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    let file = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
    try? rep.representation(using: .png, properties: [:])?.write(to: file)
    win.orderOut(nil)
    print("wrote \(file.path)")
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let tmpStore = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-snap-pairing.json")
    var p = Pairing.new(macName: "Tony's MacBook Pro")
    p.phoneName = "Galaxy Z Fold8"
    p.save(to: tmpStore)
    let store = PhoneStore(link: PhoneLink(macName: "Tony's MacBook Pro", storeURL: tmpStore, port: 47399))
    store.loadPreview(.sample(photos: photoDir))
    let unpairedURL = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-snap-none.json")
    Pairing.clear(at: unpairedURL)
    let fresh = PhoneStore(link: PhoneLink(macName: "Tony's MacBook Pro", storeURL: unpairedURL, port: 47398))
    let size = CGSize(width: 1160, height: 760)
    for dark in [false, true] {
        for pane in Pane.allCases {
            render(RootView(section: pane).environment(store), size: size, name: pane.rawValue, dark: dark)
        }
        render(RootView().environment(fresh), size: size, name: "pairing", dark: dark)
        render(SidebarSnapshot().environment(store), size: CGSize(width: 260, height: 520), name: "sidebar", dark: dark)
        render(MenuBarView().environment(store).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 340, height: 420), name: "menubar", dark: dark)
    }
    // Incoming call state.
    store.loadPreview(.sample(photos: photoDir, ringing: true))
    render(RootView(section: .messages).environment(store), size: size, name: "call", dark: false)
    render(RootView(section: .messages).environment(store), size: size, name: "call", dark: true)
    // Disconnected phone with a send that failed: the unhappy path.
    store.loadPreview(.sample(photos: photoDir, failedSend: true), offline: true)
    render(RootView(section: .messages).environment(store), size: size, name: "offline", dark: false)
    render(RootView(section: .messages).environment(store), size: size, name: "offline", dark: true)
}

