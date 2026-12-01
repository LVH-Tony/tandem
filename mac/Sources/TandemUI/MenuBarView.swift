import AppKit
import SwiftUI
import TandemKit

public struct MenuBarView: View {
    @Environment(PhoneStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                FoldGlyph(connected: store.connected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.phoneName).font(.headline)
                    Text(store.connected ? statusLine : (store.paired ? "Waiting for phone" : "Not paired")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.connected, store.status.battery >= 0 {
                    HStack(spacing: 8) {
                        if store.status.signal >= 0 { SignalBars(level: store.status.signal).help("Signal \(store.status.signal) of 4") }
                        Image(systemName: ringerSymbol).foregroundStyle(.secondary).help(ringerHelp)
                        HStack(spacing: 4) {
                            BatteryGlyph(level: store.status.battery, charging: store.status.charging)
                            Text("\(store.status.battery)%").monospacedDigit().font(.callout.weight(.medium))
                        }
                        .help(store.status.charging ? "Charging" : "On battery")
                    }
                }
            }
            if let cs = store.callState {
                CallBanner(call: cs).frame(maxWidth: .infinity)
            }
            if !store.visibleNotifications.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.visibleNotifications.prefix(4)) { n in
                        HStack(alignment: .top, spacing: 9) {
                            AppIcon(pkg: n.pkg, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(n.title.isEmpty ? n.app : n.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                Text(n.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Text(Fmt.short(n.date)).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                quick("speaker.wave.2", "Ring") { store.ring() }
                quick("doc.on.clipboard", "Clipboard") { store.sendClipboard() }
                quick("square.and.arrow.up", "Send file") { pickAndSend() }
            }
            .disabled(!store.connected)
            HStack {
                Button("Open Tandem") { openWindow(id: "main"); NSApp.activate() }
                Spacer()
                SettingsLink { Text("Settings…") }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var ringerSymbol: String {
        if store.status.dnd { return "moon.fill" }
        switch store.status.ringer {
        case "silent": return "bell.slash"
        case "vibrate": return "iphone.radiowaves.left.and.right"
        default: return "bell"
        }
    }

    private var ringerHelp: String { store.status.dnd ? "Do Not Disturb is on" : "Ringer: \(store.status.ringer ?? "normal")" }

    private var statusLine: String {
        var parts: [String] = [store.state == .connected(.lan) ? "Wi-Fi" : "Internet"]
        if let n = store.status.network, !n.isEmpty { parts.append(n) }
        if let c = store.status.carrier, !c.isEmpty { parts.append(c) }
        return parts.joined(separator: " · ")
    }

    private func quick(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15))
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    private func pickAndSend() {
        NSApp.activate()
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.prompt = "Send"
        if p.runModal() == .OK { store.sendFiles(p.urls) }
    }
}

/// The menu bar icon: a tiny Fold with the battery level when connected.
public struct MenuBarLabel: View {
    @Environment(PhoneStore.self) private var store
    public init() {}
    public var body: some View {
        if store.connected, store.status.battery >= 0 {
            Label("\(store.status.battery)%", systemImage: store.callState?.state == "ringing" ? "phone.badge.waveform.fill" : "iphone.gen3")
                .labelStyle(.titleAndIcon)
        } else {
            Image(systemName: store.paired ? "iphone.gen3.slash" : "iphone.gen3")
        }
    }
}
