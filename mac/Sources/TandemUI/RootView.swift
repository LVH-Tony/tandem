import AppKit
import SwiftUI
import TandemKit

public enum Pane: String, CaseIterable, Identifiable, Hashable {
    case messages, calls, photos, notifications, files
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .messages: return "Messages"
        case .calls: return "Calls"
        case .photos: return "Photos"
        case .notifications: return "Notifications"
        case .files: return "Files"
        }
    }
    var symbol: String {
        switch self {
        case .messages: return "message"
        case .calls: return "phone"
        case .photos: return "photo.on.rectangle"
        case .notifications: return "bell"
        case .files: return "folder"
        }
    }
}

public struct RootView: View {
    @Environment(PhoneStore.self) private var store
    @State private var section: Pane? = .messages
    @State private var showPairing = false
    @State private var dropTargeted = false
    @State private var welcome = false
    @State private var wasPaired: Bool?

    public init(section: Pane = .messages) { _section = State(initialValue: section) }

    public var body: some View {
        NavigationSplitView {
            Sidebar(section: $section)
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 300)
        } detail: {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if store.paired, !store.connected { OfflineBanner() }
                    Group {
                    if !store.paired {
                        PairingView()
                    } else {
                        switch section ?? .messages {
                        case .messages: MessagesView()
                        case .calls: CallsView()
                        case .photos: PhotosView()
                        case .notifications: NotificationsView()
                        case .files: FilesView()
                        }
                    }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.canvas)
                VStack(spacing: 8) {
                    if let cs = store.callState { CallBanner(call: cs).transition(.move(edge: .top).combined(with: .opacity)) }
                    ForEach(store.transfers.filter { !$0.finished && $0.failed == nil }) { t in TransferBanner(info: t) }
                }
                .padding(.top, 10)
                .padding(.horizontal, 16)
                .animation(.spring(duration: 0.35), value: store.callState)
            }
            .overlay(alignment: .bottom) { ToastStack() }
            .overlay { if welcome { WelcomeCard().transition(.scale(scale: 0.92).combined(with: .opacity)) } }
            .onChange(of: store.paired) { old, now in
                // First pairing: celebrate briefly, then get out of the way.
                if !old && now && !store.isPreview {
                    withAnimation(.spring(duration: 0.45, bounce: 0.25)) { welcome = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { withAnimation(.easeOut(duration: 0.3)) { welcome = false } }
                }
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(Brand.indigo, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .background(Brand.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                        .overlay(Label("Drop to send to \(store.phoneName)", systemImage: "arrow.down.to.line").font(.title3.weight(.semibold)).foregroundStyle(Brand.indigo))
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard store.connected else { return false }
                store.sendFiles(urls.filter(\.isFileURL))
                return true
            } isTargeted: { dropTargeted = $0 && store.connected && section != .files }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { store.sendClipboard() } label: { Label("Send clipboard", systemImage: "doc.on.clipboard") }
                    .help("Send the Mac clipboard to your phone")
                    .disabled(!store.connected)
                Button { pickAndSend() } label: { Label("Send files", systemImage: "square.and.arrow.up") }
                    .help("Send files to your phone")
                    .disabled(!store.connected)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tandemOpen)) { n in
            if let s = n.object as? String, let sec = Pane(rawValue: s) { section = sec }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tandemShowPairing)) { _ in showPairing = true }
        .sheet(isPresented: $showPairing) {
            PairingView(asSheet: true).frame(width: 640, height: 560)
        }
    }

    private func pickAndSend() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.prompt = "Send"
        if p.runModal() == .OK { store.sendFiles(p.urls) }
    }
}

public extension Notification.Name {
    static let tandemShowPairing = Notification.Name("tandem.pairing")
}

// MARK: sidebar

struct Sidebar: View {
    @Environment(PhoneStore.self) private var store
    @Binding var section: Pane?

    var body: some View {
        VStack(spacing: 0) {
            PhoneCard().padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
            // Plain buttons: List selection with value links / tags did not switch pages reliably.
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Pane.allCases) { p in
                        SidebarRow(pane: p, selected: (section ?? .messages) == p, badge: badge(p)) { section = p }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }

    private func badge(_ s: Pane) -> Int {
        switch s {
        case .messages: return store.unreadThreads
        case .notifications: return store.visibleNotifications.count
        default: return 0
        }
    }
}

struct SidebarRow: View {
    let pane: Pane
    let selected: Bool
    let badge: Int
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: pane.symbol).frame(width: 18).foregroundStyle(selected ? Color.white : Brand.indigo)
                Text(pane.title).foregroundStyle(selected ? Color.white : Color.primary)
                Spacer()
                if badge > 0 {
                    Text("\(badge)").font(.caption.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .background((selected ? Color.white.opacity(0.22) : Color.primary.opacity(0.08)), in: Capsule())
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(selected ? AnyShapeStyle(Brand.indigo) : AnyShapeStyle(Color.primary.opacity(hover ? 0.06 : 0)),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PhoneCard: View {
    @Environment(PhoneStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                FoldGlyph(connected: store.connected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.phoneName).font(.headline).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(dotColor).frame(width: 7, height: 7)
                        Text(connectionText).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if store.connected, store.status.battery >= 0 {
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        BatteryGlyph(level: store.status.battery, charging: store.status.charging)
                        Text("\(store.status.battery)%").monospacedDigit()
                    }
                    if store.status.signal >= 0 {
                        HStack(spacing: 4) {
                            SignalBars(level: store.status.signal)
                            if let n = store.status.network, !n.isEmpty { Text(n) }
                        }
                    }
                    if store.status.wifi { Image(systemName: "wifi") }
                    Spacer(minLength: 0)
                    Image(systemName: ringerSymbol).foregroundStyle(.secondary).help("Ringer: \(store.status.ringer ?? "normal")")
                }
                .font(.caption)
                HStack(spacing: 6) {
                    CardAction(icon: "speaker.wave.2", label: "Ring") { store.ring() }
                        .help("Ring your phone at full volume, even on silent")
                    CardAction(icon: "doc.on.clipboard", label: "Clipboard") { store.sendClipboard() }
                        .help("Send the Mac clipboard to your phone")
                    CardAction(icon: "square.and.arrow.up", label: "Send") { pickAndSend(store) }
                        .help("Send files to your phone")
                }
            }
        }
        .padding(12)
        .card(12)
    }

    private var ringerSymbol: String {
        if store.status.dnd { return "moon.fill" }
        switch store.status.ringer {
        case "silent": return "bell.slash"
        case "vibrate": return "iphone.radiowaves.left.and.right"
        default: return "bell"
        }
    }

    private var dotColor: Color {
        switch store.state {
        case .connected: return Brand.mint
        case .waiting: return Brand.amber
        case .unpaired: return .secondary
        }
    }

    private var connectionText: String {
        switch store.state {
        case .connected(.lan): return "Connected · Wi-Fi"
        case .connected(.relay): return "Connected · Internet"
        case .waiting: return "Waiting for phone"
        case .unpaired: return "Not paired"
        }
    }
}

struct CardAction: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Brand.indigo)
                Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(Brand.indigo.opacity(hover ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

@MainActor
func pickAndSend(_ store: PhoneStore) {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.canChooseDirectories = false
    p.prompt = "Send"
    if p.runModal() == .OK { store.sendFiles(p.urls) }
}

/// A small open-Fold glyph drawn with shapes.
struct FoldGlyph: View {
    let connected: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [Brand.indigo, Brand.indigo.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            HStack(spacing: 1.5) {
                RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.95)).frame(width: 8, height: 16)
                RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.95)).frame(width: 8, height: 16)
            }
            if connected {
                Circle().fill(Brand.mint).frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: 14, y: 14)
            }
        }
        .frame(width: 36, height: 36)
    }
}

// MARK: banners

struct CallBanner: View {
    @Environment(PhoneStore.self) private var store
    let call: CallState
    @State private var now = Date()
    @State private var keypad = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 14) {
            ContactAvatar(name: call.name ?? Phone.pretty(call.number), number: call.number, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.name ?? Phone.pretty(call.number)).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if call.state == "ringing" {
                Button { store.decline() } label: { Image(systemName: "phone.down.fill").frame(width: 38, height: 38) }
                    .buttonStyle(RoundAction(color: Brand.rose)).help("Decline")
                Button { store.answer() } label: { Image(systemName: "phone.fill").frame(width: 38, height: 38) }
                    .buttonStyle(RoundAction(color: Brand.mint)).help("Answer on your phone")
            } else {
                Button { store.hangUp() } label: { Image(systemName: "phone.down.fill").frame(width: 38, height: 38) }
                    .buttonStyle(RoundAction(color: Brand.rose)).help("Hang up")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if call.state != "ringing" { controlsRow.padding(.horizontal, 16).padding(.bottom, 12) }
        }
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Brand.hairline))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
        .onReceive(timer) { now = $0 }
    }

    @ViewBuilder private var controlsRow: some View {
        if let c = store.callControls, c.available {
            HStack(spacing: 8) {
                CallToggle(icon: c.muted ? "mic.slash.fill" : "mic.fill", label: c.muted ? "Unmute" : "Mute", on: c.muted) { store.setMute(!c.muted) }
                Menu {
                    ForEach(c.routes, id: \.self) { r in
                        Button { store.route(r) } label: {
                            if isCurrent(r, c) { Label(r.name, systemImage: "checkmark") } else { Text(r.name) }
                        }
                    }
                } label: {
                    CallToggleLabel(icon: routeIcon(c.route), label: routeName(c), on: c.route == "speaker" || c.route == "bluetooth")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                if c.keypad == true {
                    CallToggle(icon: "circle.grid.3x3.fill", label: "Keypad", on: keypad) { keypad.toggle() }
                        .popover(isPresented: $keypad, arrowEdge: .bottom) { KeypadPopover() }
                }
                if c.canHold || c.held {
                    CallToggle(icon: c.held ? "play.fill" : "pause.fill", label: c.held ? "Resume" : "Hold", on: c.held) { store.setHold(!c.held) }
                }
            }
        }
    }

    private func isCurrent(_ r: CallControls.Route, _ c: CallControls) -> Bool {
        r.route == c.route && (r.address == nil || r.address == c.bluetoothActive)
    }
    private func routeIcon(_ r: String?) -> String {
        switch r { case "speaker": return "speaker.wave.3.fill"; case "bluetooth": return "airpods"; case "headset": return "headphones"; default: return "iphone.gen3" }
    }
    private func routeName(_ c: CallControls) -> String {
        if c.route == "bluetooth", let a = c.bluetoothActive, let r = c.routes.first(where: { $0.address == a }) { return r.name }
        return c.routes.first { $0.route == c.route }?.name ?? "Phone"
    }

    private var subtitle: String {
        switch call.state {
        case "ringing": return "Incoming call · \(call.name != nil ? Phone.pretty(call.number) : store.phoneName)"
        case "dialing": return "Calling… audio is on your phone"
        default:
            let s = Int64(now.timeIntervalSince(call.since))
            return "On call · \(String(format: "%d:%02d", s / 60, s % 60)) · audio is on your phone"
        }
    }
}

struct CallToggleLabel: View {
    let icon: String
    let label: String
    let on: Bool
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? AnyShapeStyle(Brand.indigo) : AnyShapeStyle(Color.primary.opacity(0.08)), in: Circle())
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: 62)
    }
}

struct CallToggle: View {
    let icon: String
    let label: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { CallToggleLabel(icon: icon, label: label, on: on) }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct KeypadPopover: View {
    @Environment(PhoneStore.self) private var store
    @State private var typed = ""
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"]
    var body: some View {
        VStack(spacing: 10) {
            Text(typed.isEmpty ? " " : typed).font(.system(size: 20, weight: .medium, design: .rounded)).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 10), count: 3), spacing: 10) {
                ForEach(keys, id: \.self) { k in
                    Button { typed += k; store.dtmf(k) } label: {
                        Text(k).font(.system(size: 20, design: .rounded)).frame(width: 52, height: 52)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character(k)), modifiers: [])
                }
            }
        }
        .padding(16)
    }
}

struct RoundAction: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .background(color.opacity(configuration.isPressed ? 0.75 : 1), in: Circle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

struct OfflineBanner: View {
    @Environment(PhoneStore.self) private var store
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Waiting for **\(store.phoneName)**. Open Tandem on the phone. It connects over Wi-Fi or the internet.")
                .font(.callout)
            Spacer()
            Text("Showing what was last synced").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(Brand.amber.opacity(0.12))
        .overlay(alignment: .bottom) { Rectangle().fill(Brand.amber.opacity(0.35)).frame(height: 1) }
    }
}

struct TransferBanner: View {
    let info: TransferInfo
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: info.incoming ? "arrow.down.circle" : "arrow.up.circle").foregroundStyle(Brand.indigo)
            Text(info.name).lineLimit(1).font(.callout)
            ProgressView(value: info.fraction).frame(width: 140)
            Text(Fmt.bytes(info.size)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

struct ToastStack: View {
    @Environment(PhoneStore.self) private var store
    var body: some View {
        VStack(spacing: 6) {
            ForEach(store.toasts) { t in
                Label(t.text, systemImage: t.icon)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Brand.hairline))
                    .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 18)
        .animation(.spring(duration: 0.3), value: store.toasts)
    }
}

/// The sidebar on its own, for snapshots (an offscreen window cannot capture the real sidebar backdrop).
public struct SidebarSnapshot: View {
    @State private var section: Pane? = .messages
    public init() {}
    public var body: some View { Sidebar(section: $section).background(Color(nsColor: .windowBackgroundColor)) }
}

struct WelcomeCard: View {
    @Environment(PhoneStore.self) private var store
    @State private var drawn = false
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Brand.mint.opacity(0.15)).frame(width: 86, height: 86)
                Circle().trim(from: 0, to: drawn ? 1 : 0).stroke(Brand.mint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90)).frame(width: 86, height: 86)
                Image(systemName: "checkmark").font(.system(size: 34, weight: .bold)).foregroundStyle(Brand.mint)
                    .scaleEffect(drawn ? 1 : 0.4).opacity(drawn ? 1 : 0)
            }
            Text("\(store.phoneName) is linked").font(.title2.weight(.bold))
            Text("Texts, calls, notifications and photos now show up here.").font(.callout).foregroundStyle(.secondary)
        }
        .padding(34)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
        .onAppear { withAnimation(.easeOut(duration: 0.7)) { drawn = true } }
    }
}
