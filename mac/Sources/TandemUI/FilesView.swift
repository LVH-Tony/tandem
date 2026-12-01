import AppKit
import SwiftUI
import TandemKit

struct FilesView: View {
    @Environment(PhoneStore.self) private var store
    @State private var selection: FsEntry.ID?
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { go(parent) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).disabled(store.fsPath == "/" || !store.connected)
                Breadcrumbs(path: store.fsPath) { go($0) }
                Spacer()
                if store.fsLoading { ProgressView().controlSize(.small) }
                Button { pick() } label: { Label("Send files", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered).controlSize(.small).disabled(!store.connected)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            content
        }
        .task { if store.connected, store.fsEntries.isEmpty || store.isPreview == false { await store.listFiles(store.fsPath) } }
        .onChange(of: store.connected) { _, c in if c { Task { await store.listFiles(store.fsPath) } } }
        .dropDestination(for: URL.self) { urls, _ in
            store.sendFiles(urls.filter(\.isFileURL))
            return true
        } isTargeted: { targeted = $0 }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.indigo, style: StrokeStyle(lineWidth: 3, dash: [10, 6])).padding(12)
                    .overlay(Label("Drop to send to Downloads/Tandem", systemImage: "arrow.down.to.line").font(.headline).foregroundStyle(Brand.indigo))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if store.fsError == "permission" {
            EmptyState(symbol: "lock.shield", title: "Allow phone storage", detail: "Turn on Phone storage in Tandem on your phone (All files access) to browse it here.")
        } else if let e = store.fsError {
            EmptyState(symbol: "exclamationmark.triangle", title: "Could not open this folder", detail: e)
        } else if !store.connected {
            EmptyState(symbol: "folder", title: "Phone storage", detail: "Connect your phone to browse its files. You can drop files here to send them.")
        } else {
            Table(store.fsEntries, selection: $selection) {
                TableColumn("Name") { e in
                    HStack(spacing: 8) {
                        Image(nsImage: icon(for: e)).resizable().frame(width: 18, height: 18)
                        Text(e.name).lineLimit(1)
                    }
                }
                TableColumn("Modified") { e in Text(Fmt.full.string(from: e.modified)).foregroundStyle(.secondary) }.width(170)
                TableColumn("Size") { e in Text(e.dir ? "\(e.size) items" : Fmt.bytes(e.size)).foregroundStyle(.secondary) }.width(90)
            }
            .contextMenu(forSelectionType: FsEntry.ID.self) { ids in
                if let id = ids.first, let e = store.fsEntries.first(where: { $0.id == id }), !e.dir {
                    Button("Download to Mac") { store.download(e) }
                }
            } primaryAction: { ids in
                guard let id = ids.first, let e = store.fsEntries.first(where: { $0.id == id }) else { return }
                if e.dir { go((store.fsPath as NSString).appendingPathComponent(e.name)) } else { store.download(e) }
            }
        }
    }

    private var parent: String { (store.fsPath as NSString).deletingLastPathComponent.isEmpty ? "/" : (store.fsPath as NSString).deletingLastPathComponent }
    private func go(_ p: String) { Task { await store.listFiles(p) } }

    private func icon(for e: FsEntry) -> NSImage {
        if e.dir { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (e.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: .init(filenameExtension: ext) ?? .data)
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.prompt = "Send"
        if p.runModal() == .OK { store.sendFiles(p.urls) }
    }
}

struct Breadcrumbs: View {
    let path: String
    let go: (String) -> Void
    var body: some View {
        let parts = path.split(separator: "/").map(String.init)
        HStack(spacing: 4) {
            Button("Phone") { go("/") }.buttonStyle(.plain).font(.title3.weight(.semibold))
            ForEach(Array(parts.enumerated()), id: \.offset) { i, name in
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                Button(name) { go("/" + parts[0...i].joined(separator: "/")) }
                    .buttonStyle(.plain).font(.title3.weight(i == parts.count - 1 ? .semibold : .regular))
                    .foregroundStyle(i == parts.count - 1 ? .primary : .secondary)
            }
        }
        .lineLimit(1)
    }
}
