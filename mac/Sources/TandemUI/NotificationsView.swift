import SwiftUI
import TandemKit

struct NotificationsView: View {
    @Environment(PhoneStore.self) private var store
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications").font(.title2.weight(.semibold))
                    Text("Live from \(store.phoneName)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !store.visibleNotifications.isEmpty {
                    Button("Dismiss all on phone") { confirmClear = true }.buttonStyle(.bordered).controlSize(.small)
                        .confirmationDialog("Dismiss \(store.visibleNotifications.count) notifications on \(store.phoneName)?", isPresented: $confirmClear) {
                            Button("Dismiss all", role: .destructive) { store.clearNotifications() }
                        } message: { Text("They disappear from the phone too.") }
                }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            if store.visibleNotifications.isEmpty {
                EmptyState(symbol: "bell.badge", title: "You're all caught up",
                           detail: store.connected ? "Notifications from your phone show up here and as Mac banners. Reply right from the banner."
                                                   : "Connect your phone to mirror its notifications.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(grouped, id: \.0) { pkg, items in
                            AppGroup(pkg: pkg, items: items)
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 24)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var grouped: [(String, [PhoneNotification])] {
        var order: [String] = []
        var map: [String: [PhoneNotification]] = [:]
        for n in store.visibleNotifications {
            if map[n.pkg] == nil { order.append(n.pkg) }
            map[n.pkg, default: []].append(n)
        }
        return order.map { ($0, map[$0]!) }
    }
}

struct AppGroup: View {
    @Environment(PhoneStore.self) private var store
    let pkg: String
    let items: [PhoneNotification]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text((items.first?.app ?? pkg).uppercased()).font(.caption.weight(.semibold)).tracking(0.6)
                Text("\(items.count)").font(.caption2.weight(.bold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                Spacer()
                Menu {
                    Button("Mute \(items.first?.app ?? "this app") on the Mac") { store.mute(pkg) }
                    Button("Dismiss all from this app") { items.forEach { store.dismiss($0) } }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .foregroundStyle(.secondary)
            ForEach(items) { n in NotificationCard(n: n) }
        }
    }
}

struct AppIcon: View {
    @Environment(PhoneStore.self) private var store
    let pkg: String
    var size: CGFloat = 32
    var body: some View {
        Group {
            if let i = store.appIcons[pkg] {
                Image(nsImage: i).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.25).fill(Palette.pair(for: pkg).0.opacity(0.3))
                    .overlay(Image(systemName: "app.badge").font(.system(size: size * 0.5)).foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
    }
}

struct NotificationCard: View {
    @Environment(PhoneStore.self) private var store
    let n: PhoneNotification
    @State private var replying = false
    @State private var reply = ""
    @State private var hover = false
    @State private var expanded = false
    @FocusState private var focus: Bool
    private var long: Bool { n.text.count > 320 || n.text.filter { $0 == "\n" }.count > 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(pkg: n.pkg, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(n.title.isEmpty ? n.app : n.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Text(Fmt.short(n.date)).font(.caption).foregroundStyle(.secondary)
                    }
                    if !n.text.isEmpty {
                        Text(n.text).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.85)).lineLimit(expanded ? nil : 6).textSelection(.enabled)
                        if long {
                            Button(expanded ? "Show less" : "Show more") { expanded.toggle() }.buttonStyle(.link).font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            if n.replyAction != nil || !n.plainActions.isEmpty {
                HStack(spacing: 8) {
                    if n.replyAction != nil {
                        Button { replying.toggle(); focus = replying } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    }
                    ForEach(n.plainActions.prefix(3), id: \.id) { a in
                        Button(a.title ?? "") { store.perform(n, action: a) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.small)
                .padding(.leading, 48)
            }
            if replying, let a = n.replyAction {
                HStack(spacing: 8) {
                    TextField("Reply to \(n.title.isEmpty ? n.app : n.title)", text: $reply)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus)
                        .onSubmit { send(a) }
                    Button("Send") { send(a) }.buttonStyle(.borderedProminent).tint(Brand.indigo).disabled(reply.isEmpty)
                }
                .padding(.leading, 48)
            }
        }
        .padding(14)
        .card(14)
        .overlay(alignment: .topTrailing) {
            // Always in the hierarchy (keyboard + VoiceOver); only its look changes on hover.
            Button { store.dismiss(n) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20)
                    .background(.regularMaterial, in: Circle()).overlay(Circle().strokeBorder(Brand.hairline))
            }
            .buttonStyle(.plain).offset(x: 7, y: -7).help("Dismiss on your phone")
            .opacity(hover ? 1 : 0.001)
            .accessibilityLabel("Dismiss on phone")
        }
        .accessibilityAction(named: "Dismiss on phone") { store.dismiss(n) }
        .onHover { hover = $0 }
    }

    private func send(_ a: NotifAction) {
        guard !reply.isEmpty else { return }
        store.perform(n, action: a, text: reply)
        reply = ""
        replying = false
    }
}
