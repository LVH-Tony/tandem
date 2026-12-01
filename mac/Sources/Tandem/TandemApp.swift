import AppKit
import SwiftUI
import TandemKit
import TandemUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct TandemApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var store: PhoneStore

    init() {
        let s = PhoneStore()
        s.notifier = MacNotifier(store: s)
        s.start()
        _store = State(initialValue: s)
    }

    var body: some Scene {
        Window("Tandem", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1160, height: 760)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .newItem) {
                Button("Send Clipboard to Phone") { store.sendClipboard() }.keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Ring Phone") { store.ring() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Pair a Phone…") { NotificationCenter.default.post(name: .tandemShowPairing, object: nil) }
            }
        }

        MenuBarExtra {
            MenuBarView().environment(store)
        } label: {
            MenuBarLabel().environment(store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(store)
        }
    }
}
