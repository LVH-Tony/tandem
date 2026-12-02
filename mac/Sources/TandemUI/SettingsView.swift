import AppKit
import ServiceManagement
import SwiftUI
import TandemKit

extension SettingsView {
    func applyRelay() {
        let v = relayDraft.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty {
            guard let u = URL(string: v), ["https", "wss", "http", "ws"].contains(u.scheme ?? ""), u.host != nil else {
                relayError = "Enter a full address like https://tandem-relay.example.workers.dev"
                return
            }
        }
        relayError = nil
        UserDefaults.standard.set(v, forKey: "relayURL")
        _ = store.newPairing()
        NotificationCenter.default.post(name: .tandemShowPairing, object: nil)
    }
}

public struct SettingsView: View {
    @Environment(PhoneStore.self) private var store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var confirmUnpair = false
    @State private var relayDraft = UserDefaults.standard.string(forKey: "relayURL") ?? ""
    @State private var relayError: String?

    public init() {}

    public var body: some View {
        @Bindable var store = store
        TabView {
            Form {
                Section("Phone") {
                    LabeledContent("Paired with", value: store.paired ? store.phoneName : "Nothing yet")
                    LabeledContent("Connection") {
                        switch store.state {
                        case .connected(.lan): Text("Wi-Fi (direct)")
                        case .connected(.relay): Text("Internet relay, end-to-end encrypted")
                        case .waiting: Text("Waiting for the phone")
                        case .unpaired: Text("Not paired")
                        }
                    }
                    HStack {
                        Button("Show pairing code…") { NotificationCenter.default.post(name: .tandemShowPairing, object: nil) }
                        Button("Unpair…", role: .destructive) { confirmUnpair = true }.disabled(!store.paired)
                    }
                }
                Section("Relay") {
                    TextField("Relay", text: $relayDraft, prompt: Text(Pairing.builtInRelay))
                    Text("Used when the phone and the Mac are not on the same Wi-Fi. Leave empty for the shared public relay, or deploy your own from relay/ in the source. Changing it makes a new pairing code.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let relayError { Text(relayError).font(.caption).foregroundStyle(Brand.rose) }
                    HStack {
                        Button("Use this relay and show a new code") { applyRelay() }
                            .disabled(relayDraft.trimmingCharacters(in: .whitespaces) == (UserDefaults.standard.string(forKey: "relayURL") ?? ""))
                    }
                }
                Section("Mac") {
                    Toggle("Open Tandem at login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, on in
                            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
                                launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                    Toggle("Sync clipboard from Mac to phone automatically", isOn: $store.clipboardSync)
                    Text("Tandem never sends copies from password managers. Phone → Mac: use Send clipboard on the phone or its quick tile.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Banners") {
                    Toggle("Show phone notifications as Mac banners", isOn: $store.banners)
                }
                Section("Muted apps") {
                    if store.mutedApps.isEmpty {
                        Text("None. Mute an app from its menu in Notifications.").foregroundStyle(.secondary)
                    }
                    ForEach(store.mutedApps.sorted(), id: \.self) { pkg in
                        HStack {
                            AppIcon(pkg: pkg, size: 20)
                            Text(store.notifications.first { $0.pkg == pkg }?.app ?? pkg)
                            Spacer()
                            Button("Unmute") { store.mutedApps.remove(pkg) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Notifications", systemImage: "bell") }

            Form {
                Section("Photos") {
                    Toggle("Import new photos automatically", isOn: $store.autoImport)
                    LabeledContent("Folder") {
                        Button(PhoneStore.importFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                            NSWorkspace.shared.open(PhoneStore.importFolder)
                        }.buttonStyle(.link)
                    }
                    Text("While the phone is connected, Tandem copies new shots from the last day at full quality.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Photos", systemImage: "photo") }

            Form {
                Section("What Tandem cannot do") {
                    Label("Call audio stays on the phone or its earbuds. Android does not let apps carry call audio to another device.", systemImage: "phone")
                    Label("New conversations go out as SMS. Answer RCS chats from their notification.", systemImage: "message")
                    Label("You can view picture messages but not send them.", systemImage: "photo")
                    Label("No screen mirroring or app streaming.", systemImage: "rectangle.on.rectangle.slash")
                }
                .labelStyle(.titleAndIcon)
                Section("Privacy") {
                    Text("Phone and Mac share a key made when you scan the code. On the same Wi-Fi they talk directly. Elsewhere they use a relay that never sees names or content, only a random room id and the timing and size of encrypted frames. Files over 200 MB need the same Wi-Fi.")
                        .font(.callout)
                    LabeledContent("Relay in use", value: store.link.pairing?.relayURL ?? Pairing.defaultRelay)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 430)
        .confirmationDialog("Unpair \(store.phoneName)?", isPresented: $confirmUnpair) {
            Button("Unpair", role: .destructive) { store.unpair() }
        } message: { Text("You'll need to scan a new code to connect again.") }
    }
}
