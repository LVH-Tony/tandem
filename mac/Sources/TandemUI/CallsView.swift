import SwiftUI
import TandemKit

struct CallsView: View {
    @Environment(PhoneStore.self) private var store
    @State private var number = ""
    @State private var filter = 0

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text("Recent").font(.title2.weight(.semibold))
                    Spacer()
                    Picker("", selection: $filter) { Text("All").tag(0); Text("Missed").tag(1) }
                        .pickerStyle(.segmented).frame(width: 150).labelsHidden()
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)
                if store.missing.contains("call") { PermissionNote(feature: "Calls").padding(.horizontal, 20).padding(.bottom, 8) }
                if shown.isEmpty {
                    EmptyState(symbol: "phone", title: "No calls yet", detail: "Calls to and from your phone show up here.")
                } else {
                    List(shown) { c in CallRow(call: c) { store.dial(c.number ?? "") } }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity)
            Divider()
            Dialer(number: $number)
                .frame(width: 300)
                .background(Brand.card.opacity(0.6))
        }
    }

    private var shown: [CallEntry] { filter == 1 ? store.calls.filter { $0.type == "missed" } : store.calls }
}

struct CallRow: View {
    @Environment(PhoneStore.self) private var store
    let call: CallEntry
    let onCall: () -> Void

    var body: some View {
        let name = call.name ?? store.contactName(call.number) ?? Phone.pretty(call.number)
        HStack(spacing: 12) {
            ContactAvatar(name: name, number: call.number, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(call.type == "missed" ? Brand.rose : .primary)
                HStack(spacing: 4) {
                    Image(systemName: icon).font(.caption2)
                    Text(label)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Fmt.short(call.when)).font(.caption).foregroundStyle(.secondary)
            Button(action: onCall) { Image(systemName: "phone.fill") }
                .buttonStyle(.borderless).foregroundStyle(Brand.mint).help("Call back from your phone")
                .disabled(!store.connected || call.number == nil)
        }
        .padding(.vertical, 5)
    }

    private var icon: String {
        switch call.type {
        case "incoming": return "phone.arrow.down.left"
        case "outgoing": return "phone.arrow.up.right"
        case "missed": return "phone.arrow.down.left"
        case "declined", "blocked": return "phone.down"
        default: return "phone"
        }
    }

    private var label: String {
        let base = call.type.capitalized
        return call.duration > 0 ? "\(base) · \(Fmt.duration(call.duration))" : base
    }
}

struct Dialer: View {
    @Environment(PhoneStore.self) private var store
    @Binding var number: String
    private let keys: [(String, String)] = [("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
                                            ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", "")]

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 10)
            TextField("Name or number", text: $number)
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .medium, design: .rounded))
                .multilineTextAlignment(.center)
                .onSubmit { call() }
            Text(matchName ?? (number.isEmpty || callable ? " " : "No contact matches. Enter a number."))
                .font(.caption).foregroundStyle(number.isEmpty || callable ? Color.secondary : Brand.rose)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 16), count: 3), spacing: 12) {
                ForEach(keys, id: \.0) { k in
                    Button { number += k.0 } label: {
                        VStack(spacing: 0) {
                            Text(k.0).font(.system(size: 22, weight: .regular, design: .rounded))
                            Text(k.1).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary).frame(height: 10)
                        }
                        .frame(width: 60, height: 60)
                        .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 22) {
                Color.clear.frame(width: 40, height: 40)
                Button(action: call) {
                    Image(systemName: "phone.fill").frame(width: 58, height: 58)
                }
                .buttonStyle(RoundAction(color: Brand.mint))
                .disabled(!store.connected || !callable)
                .keyboardShortcut(.return, modifiers: [])
                Button { if !number.isEmpty { number.removeLast() } } label: { Image(systemName: "delete.left").font(.title3) }
                    .buttonStyle(.borderless).frame(width: 40, height: 40).opacity(number.isEmpty ? 0 : 1)
            }
            Text("Your phone places the call. Talk on the phone or its earbuds.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            Spacer(minLength: 10)
        }
        .padding(.vertical, 16)
    }

    private var contactMatch: (String, String)? {
        let q = number.lowercased()
        guard q.contains(where: \.isLetter) else { return nil }
        for c in store.contacts where c.name.lowercased().contains(q) { if let n = c.numbers.first { return (c.name, n.n) } }
        return nil
    }
    private var matchName: String? {
        if let m = contactMatch { return "\(m.0) · \(m.1)" }
        return store.contactName(number)
    }
    private var resolved: String { contactMatch?.1 ?? number }
    private var callable: Bool { resolved.filter(\.isNumber).count >= 3 && (contactMatch != nil || !number.contains(where: \.isLetter)) }
    private func call() { if callable { store.dial(resolved) } }
}
