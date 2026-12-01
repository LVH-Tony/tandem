import AppKit
import AVKit
import QuickLookUI
import SwiftUI
import TandemKit
import UniformTypeIdentifiers

struct PhotosView: View {
    @Environment(PhoneStore.self) private var store
    @State private var open: PhotoItem?
    @State private var size: CGFloat = 150

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photos").font(.title2.weight(.semibold))
                    Text(store.photosTotal > 0 ? "\(store.photosTotal.formatted()) on \(store.phoneName)" : "Recent photos and videos")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.photosLoading { ProgressView().controlSize(.small) }
                Slider(value: $size, in: 100...260).frame(width: 110).help("Thumbnail size")
                Button { Task { await store.reloadPhotos() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh").disabled(!store.connected)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            if store.missing.contains("photo") { PermissionNote(feature: "Photos").padding(.horizontal, 20).padding(.bottom, 8) }
            if store.photos.isEmpty {
                EmptyState(symbol: "photo.on.rectangle.angled", title: "No photos yet",
                           detail: "New shots from your phone appear here within seconds. Drag any of them to Finder.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups, id: \.0) { day, items in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(day).font(.headline).padding(.leading, 2)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.4), spacing: 6)], spacing: 6) {
                                    ForEach(items) { p in
                                        PhotoTile(photo: p)
                                            .aspectRatio(1, contentMode: .fit)
                                            .onTapGesture(count: 2) { open = p }
                                            .onTapGesture { open = p }
                                            .onAppear { if p.id == store.photos.last?.id { Task { await store.loadMorePhotos() } } }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 24)
                }
            }
        }
        .sheet(item: $open) { p in PhotoViewer(photo: p, all: store.photos) }
    }

    private var groups: [(String, [PhotoItem])] {
        var out: [(String, [PhotoItem])] = []
        for p in store.photos {
            let d = Fmt.dayHeader(p.when)
            if out.last?.0 == d { out[out.count - 1].1.append(p) } else { out.append((d, [p])) }
        }
        return out
    }
}

struct PhotoTile: View {
    @Environment(PhoneStore.self) private var store
    let photo: PhotoItem
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(Color.primary.opacity(0.06))
                if let image {
                    Image(nsImage: image).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height).clipped()
                        .transition(.opacity)
                }
                if photo.isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                        if let d = photo.duration, d > 0 { Text(Fmt.duration(d / 1000)) }
                    }
                    .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(hover ? Brand.indigo : .clear, lineWidth: 2))
        }
        .onHover { hover = $0 }
        .task(id: photo.id) {
            if let i = store.cached("thumb-\(photo.id)") { image = i; return }
            let i = await store.thumbnail(photo)
            withAnimation(.easeOut(duration: 0.2)) { image = i }
        }
        .onDrag { PhotoDrag.provider(for: photo, store: store) }
        .contextMenu {
            Button("Save to Downloads") { Task { await store.saveOriginal(photo) } }
            Button("Copy") { Task { if let u = await store.saveOriginal(photo, to: FileManager.default.temporaryDirectory, reveal: false), let i = NSImage(contentsOf: u) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([i]) } } }
            Divider()
            Button("Delete from Phone…", role: .destructive) { store.deletePhoto(photo) }
        }
    }
}

/// Drag a photo out to Finder: the original downloads from the phone when dropped.
enum PhotoDrag {
    @MainActor
    static func provider(for p: PhotoItem, store: PhoneStore) -> NSItemProvider {
        let provider = NSItemProvider()
        let type = UTType(mimeType: p.mime ?? "") ?? (p.isVideo ? .movie : .jpeg)
        provider.suggestedName = p.name
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
            let progress = Progress(totalUnitCount: 100)
            Task { @MainActor in
                do {
                    let u = try await store.original(p) { progress.completedUnitCount = Int64($0 * 100) }
                    done(u, false, nil)
                } catch { done(nil, false, error) }
            }
            return progress
        }
        return provider
    }
}

struct PhotoViewer: View {
    @Environment(PhoneStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var photo: PhotoItem
    let all: [PhotoItem]
    @State private var image: NSImage?
    @State private var fileURL: URL?
    @State private var player: AVPlayer?
    @State private var progress: Double = 0
    @State private var failed: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(photo.name ?? "Photo").font(.headline).lineLimit(1)
                    Text(meta).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                Button { step(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: []).disabled(index >= all.count - 1)
                Button { Task { await store.saveOriginal(photo) } } label: { Label("Save", systemImage: "square.and.arrow.down") }
                Button { if let fileURL { NSWorkspace.shared.open(fileURL) } } label: { Label("Open", systemImage: "arrow.up.forward.app") }.disabled(fileURL == nil)
                Button(role: .destructive) { store.deletePhoto(photo) } label: { Label("Delete", systemImage: "trash") }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            ZStack {
                Color.black.opacity(0.92)
                if let player {
                    VideoPlayer(player: player)
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(10)
                        .onDrag { PhotoDrag.provider(for: photo, store: store) }
                } else if let failed {
                    Text(failed).foregroundStyle(.white.opacity(0.8))
                } else {
                    if let t = store.cached("thumb-\(photo.id)") { Image(nsImage: t).resizable().scaledToFit().blur(radius: 6).opacity(0.6) }
                    VStack(spacing: 10) {
                        ProgressView(value: progress).frame(width: 200).tint(.white)
                        Text("Loading original from your phone…").font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
        }
        .frame(minWidth: 820, idealWidth: 980, minHeight: 620, idealHeight: 760)
        .task(id: photo.id) { await load() }
        .onDisappear { player?.pause(); if let fileURL { Transfers.discard(fileURL) } }
    }

    private var index: Int { all.firstIndex(where: { $0.id == photo.id }) ?? 0 }
    private func step(_ d: Int) {
        let i = index + d
        guard all.indices.contains(i) else { return }
        photo = all[i]
    }

    private var meta: String {
        var parts = [Fmt.full.string(from: photo.when)]
        if let w = photo.w, let h = photo.h, w > 0 { parts.append("\(w) × \(h)") }
        if let s = photo.size { parts.append(Fmt.bytes(s)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        if let old = fileURL { Transfers.discard(old) }  // the previous photo's temp original
        image = nil; player = nil; fileURL = nil; failed = nil; progress = 0
        do {
            let u = try await store.original(photo) { p in Task { @MainActor in progress = p } }
            fileURL = u
            if photo.isVideo { player = AVPlayer(url: u) } else { image = NSImage(contentsOf: u) }
        } catch { failed = "Could not load: \(error)" }
    }
}
