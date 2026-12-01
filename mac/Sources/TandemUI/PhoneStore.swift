import AppKit
import Foundation
import Observation
import TandemKit

public struct Toast: Identifiable, Equatable {
    public let id = UUID()
    public var icon: String
    public var text: String
}

/// Everything the UI shows about the phone, fed by PhoneLink.
@MainActor
@Observable
public final class PhoneStore {
    public let link: PhoneLink
    public private(set) var state: LinkState = .unpaired
    public private(set) var status = PhoneStatus()
    public private(set) var notifications: [PhoneNotification] = []
    public private(set) var threads: [SmsThread] = []
    public private(set) var messages: [String: [SmsMessage]] = [:]
    public private(set) var chats: [String: RcsChat] = PhoneStore.loadChats()
    public private(set) var contacts: [Contact] = []
    public private(set) var calls: [CallEntry] = []
    public private(set) var callState: CallState?
    public private(set) var callControls: CallControls?
    public private(set) var photos: [PhotoItem] = []
    public private(set) var photosTotal = 0
    public private(set) var photosLoading = false
    public private(set) var fsPath = "/"
    public private(set) var fsEntries: [FsEntry] = []
    public private(set) var fsLoading = false
    public private(set) var transfers: [TransferInfo] = []
    public private(set) var toasts: [Toast] = []
    public private(set) var missing: Set<String> = []
    public private(set) var appIcons: [String: NSImage] = [:]
    public private(set) var lastError: String?
    /// Bumped on link state changes so views re-read `paired` (pairing lives in PhoneLink, outside observation).
    public private(set) var pairingVersion = 0
    public var fsError: String?

    /// Observed so rows re-render with names once contacts arrive after the threads.
    private var contactIndex: [String: Contact] = [:]
    @ObservationIgnored private let images = NSCache<NSString, NSImage>()
    @ObservationIgnored private var iconRequests: Set<String> = []
    @ObservationIgnored private var clipTimer: Timer?
    @ObservationIgnored private var lastChangeCount = NSPasteboard.general.changeCount
    /// The last text that crossed the link either way. Never send it again, or a mirrored clipboard
    /// (the Android emulator mirrors the host's) ping-pongs forever.
    @ObservationIgnored private var lastClipText: String?
    @ObservationIgnored private var lastClipSent = Date.distantPast
    @ObservationIgnored private var photoRefreshTask: Task<Void, Never>?
    @ObservationIgnored public var notifier: MacNotifier?
    @ObservationIgnored public var isPreview = false

    // Settings (UserDefaults-backed)
    public var clipboardSync: Bool { didSet { UserDefaults.standard.set(clipboardSync, forKey: "clipboardSync") } }
    public var banners: Bool { didSet { UserDefaults.standard.set(banners, forKey: "banners") } }
    public var autoImport: Bool { didSet { UserDefaults.standard.set(autoImport, forKey: "autoImport"); if autoImport { Task { await importNewPhotos() } } } }
    public var mutedApps: Set<String> { didSet { UserDefaults.standard.set(Array(mutedApps), forKey: "mutedApps") } }

    public static var importFolder: URL {
        let u = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Tandem", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    public init(link: PhoneLink? = nil) {
        self.link = link ?? PhoneLink()
        let d = UserDefaults.standard
        d.register(defaults: ["clipboardSync": true, "banners": true, "autoImport": false])
        clipboardSync = d.bool(forKey: "clipboardSync")
        banners = d.bool(forKey: "banners")
        autoImport = d.bool(forKey: "autoImport")
        mutedApps = Set(d.stringArray(forKey: "mutedApps") ?? [])
        state = self.link.state
    }

    // MARK: lifecycle

    public func start() {
        link.onState = { [weak self] s in
            guard let self else { return }
            self.state = s
            self.pairingVersion += 1
            if !s.isConnected, self.callState?.state == "ringing" { self.callState = nil }
        }
        link.onFrame = { [weak self] f in self?.handle(f) }
        link.transfers.onChange = { [weak self] info in self?.updateTransfer(info) }
        link.transfers.onIncomingFile = { [weak self] info in
            guard let self else { throw TandemError.remote("closing") }
            return try self.receivedFile(info)
        }
        link.start()
        state = link.state
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchClipboard() }
        }
    }

    public var connected: Bool { state.isConnected }
    /// True once a phone has completed a handshake with the current pairing (a code alone is not a pairing).
    public var paired: Bool { _ = pairingVersion; return link.pairing?.pairedAt != nil }
    public var phoneName: String { status.device?.name ?? link.phoneName ?? "Your phone" }
    public var unreadThreads: Int { threads.filter(\.unread).count + chats.values.filter(\.unread).count }

    /// SMS threads and RCS chats together, newest first.
    public var conversations: [Conversation] {
        (threads.map(Conversation.sms) + chats.values.map(Conversation.chat)).sorted { $0.date > $1.date }
    }
    public var visibleNotifications: [PhoneNotification] { notifications.filter { !mutedApps.contains($0.pkg) } }

    public func newPairing() -> String? {
        link.newPairing()
        pairingVersion += 1
        resetData()
        return link.pairingLink()
    }

    public func unpair() {
        link.unpair()
        pairingVersion += 1
        resetData()
    }

    private func resetData() {
        status = PhoneStatus()
        notifications = []; threads = []; messages = [:]; contacts = []; contactIndex = [:]
        calls = []; callState = nil; photos = []; photosTotal = 0; fsEntries = []; fsPath = "/"
    }

    public func toast(_ icon: String, _ text: String) {
        let t = Toast(icon: icon, text: text)
        toasts.append(t)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in self?.toasts.removeAll { $0.id == t.id } }
    }

    // MARK: incoming frames

    func handle(_ f: Frame) {
        switch f.type {
        case "_connected":
            Task { await refreshAll() }
        case "status":
            if let s = try? f.decode(PhoneStatus.self) { status = s }
        case "notif.post":
            guard let n = try? f.decode(PhoneNotification.self) else { return }
            let isNew = !notifications.contains { $0.key == n.key }
            notifications.removeAll { $0.key == n.key }
            notifications.insert(n, at: 0)
            notifications.sort { $0.time > $1.time }
            if notifications.count > 300 { notifications.removeLast(notifications.count - 300) }
            requestIcon(n.pkg)
            if let c = n.chat { mergeChat(c, key: n.key) }
            if isNew, banners, !mutedApps.contains(n.pkg), n.call != true, n.silent != true,
               Date().timeIntervalSince(n.date) < 120 {
                notifier?.post(n, icon: appIcons[n.pkg])
            }
        case "notif.remove":
            if let k = f["key"]?.string {
                notifications.removeAll { $0.key == k }
                notifier?.remove(key: k)
            }
        case "sms.new":
            guard let m = try? f.decode(SmsNew.self) else { return }
            var list = messages[m.threadId] ?? []
            // Replace an optimistic pending copy with the real one.
            if m.message.outgoing, let i = list.firstIndex(where: { $0.id.hasPrefix("local-") && $0.body == m.message.body }) {
                list.remove(at: i)
            }
            if !list.contains(where: { $0.id == m.message.id }) { list.append(m.message) }
            messages[m.threadId] = list.sorted { $0.date < $1.date }
            if let i = threads.firstIndex(where: { $0.id == m.threadId }) {
                threads[i].snippet = m.message.body.isEmpty ? "Photo" : m.message.body
                threads[i].date = m.message.date
                if !m.message.outgoing { threads[i].unread = true }
                let t = threads.remove(at: i)
                threads.insert(t, at: 0)
            } else {
                Task { await loadThreads() }
            }
        case "call.state":
            let st = f["state"]?.string ?? "idle"
            if st == "idle" {
                if callState != nil { Task { await loadCalls() } }
                callState = nil
                notifier?.removeCall()
            } else {
                let number = f["number"]?.string ?? callState?.number
                let name = f["name"]?.string ?? contactName(number)
                let cs = CallState(state: st, number: number, name: name, incoming: f["incoming"]?.bool ?? false,
                                   since: callState?.state == st ? (callState?.since ?? Date()) : Date())
                let wasRinging = callState?.state == "ringing"
                callState = cs
                if st == "ringing", !wasRinging || callState?.number != number { notifier?.postCall(cs) }
                if st == "offhook" { notifier?.removeCall() }
            }
        case "call.controls":
            callControls = try? f.decode(CallControls.self)
        case "photos.changed":
            photoRefreshTask?.cancel()
            photoRefreshTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                await reloadPhotos()
                if autoImport { await importNewPhotos() }
            }
        case "clip":
            let text = f["text"]?.string ?? ""
            guard !text.isEmpty, text != lastClipText else { return }
            lastClipText = text
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            lastChangeCount = pb.changeCount
            toast("doc.on.clipboard", "Copied from \(phoneName)")
        case "share.url":
            if let s = f["url"]?.string, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(u)
                toast("safari", "Opened a link from \(phoneName)")
            }
        case "share.text":
            let text = f["text"]?.string ?? ""
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            lastChangeCount = pb.changeCount
            lastClipText = text
            toast("text.bubble", "Text from \(phoneName) is on your clipboard")
        default:
            break
        }
    }

    // MARK: RCS chats (from notifications)

    private static var chatsURL: URL { Pairing.storeURL.deletingLastPathComponent().appendingPathComponent("chats.json") }
    static func loadChats() -> [String: RcsChat] {
        guard let d = try? Data(contentsOf: chatsURL), let list = try? JSONDecoder().decode([RcsChat].self, from: d) else { return [:] }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
    private func saveChats() {
        guard !isPreview, let d = try? JSONEncoder().encode(Array(chats.values)) else { return }
        try? d.write(to: Self.chatsURL, options: .atomic)
    }

    private static let selfNames: Set<String> = ["you", "me", "bạn", "tôi"]

    private func mergeChat(_ c: NotifChat, key: String) {
        // Google Messages notifies for plain SMS too. Wait a moment for the SMS provider; if the text is
        // there, it is an SMS thread already and needs no chat copy.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, let last = c.messages.last else { return }
            let isSms = self.threads.contains { t in
                abs(t.date - last.time) < 300_000 && (t.snippet == last.text || (self.messages[t.id]?.last?.body == last.text))
            }
            if isSms && self.chats[c.id] == nil { return }
            var chat = self.chats[c.id] ?? RcsChat(id: c.id, title: c.title, group: c.group ?? false, messages: [], unread: false, lastKey: nil)
            chat.title = c.title.isEmpty ? chat.title : c.title
            chat.lastKey = key
            var added = false
            for m in c.messages {
                let mine = m.sender == nil || Self.selfNames.contains((m.sender ?? "").lowercased())
                let msg = RcsChat.Msg(sender: mine ? nil : m.sender, text: m.text, time: m.time, outgoing: mine)
                // The notification repeats earlier messages: keep each once (own replies were added locally).
                if !chat.messages.contains(where: { $0.text == msg.text && ($0.time == msg.time || ($0.outgoing && msg.outgoing && abs($0.time - msg.time) < 120_000)) }) {
                    chat.messages.append(msg)
                    if !mine { added = true }
                }
            }
            chat.messages.sort { $0.time < $1.time }
            if chat.messages.count > 300 { chat.messages.removeFirst(chat.messages.count - 300) }
            if added { chat.unread = true }
            self.chats[c.id] = chat
            self.saveChats()
        }
    }

    public func markChatRead(_ id: String) {
        guard chats[id]?.unread == true else { return }
        chats[id]?.unread = false
        saveChats()
    }

    /// Replies through the messaging app's notification (the only way in for RCS).
    @discardableResult
    public func replyChat(_ id: String, text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, var chat = chats[id] else { return false }
        guard let n = notifications.first(where: { $0.chat?.id == id && $0.replyAction != nil }) ?? notifications.first(where: { $0.key == chat.lastKey && $0.replyAction != nil }),
              let a = n.replyAction else {
            toast("exclamationmark.bubble", "That chat's notification is gone on the phone. Reply there, or wait for their next message.")
            return false
        }
        perform(n, action: a, text: t)
        chat.messages.append(.init(sender: nil, text: t, time: Int64(Date().timeIntervalSince1970 * 1000), outgoing: true))
        chats[id] = chat
        saveChats()
        return true
    }

    public func canReplyChat(_ id: String) -> Bool {
        notifications.contains { $0.chat?.id == id && $0.replyAction != nil }
    }

    // MARK: refresh

    public func refreshAll() async {
        guard connected else { return }
        missing = []
        async let c: Void = loadContacts()
        async let t: Void = loadThreads()
        async let l: Void = loadCalls()
        async let p: Void = reloadPhotos()
        _ = await (c, t, l, p)
        if autoImport { await importNewPhotos() }
    }

    private func noteError(_ e: Error, feature: String) {
        let s = "\(e)"
        if s.hasPrefix("permission:") { missing.insert(String(s.dropFirst("permission:".count))) } else { lastError = "\(feature): \(s)" }
    }

    public func loadContacts() async {
        do {
            let f = try await link.request(["t": "contacts.req"], timeout: 30)
            contacts = try f.decode(ContactsReply.self).contacts
            var idx: [String: Contact] = [:]
            for c in contacts { for n in c.numbers { idx[Phone.key(n.n)] = c } }
            contactIndex = idx
        } catch { noteError(error, feature: "contacts") }
    }

    public func loadThreads() async {
        do {
            let f = try await link.request(["t": "sms.threads.req", "limit": 300], timeout: 30)
            threads = try f.decode(ThreadsReply.self).threads
            missing.remove("sms")
        } catch { noteError(error, feature: "messages") }
    }

    public func loadThread(_ id: String, older: Bool = false) async {
        do {
            var h: [String: JSON] = ["t": "sms.thread.req", "threadId": .string(id), "limit": 80]
            if older, let first = messages[id]?.first { h["before"] = .number(Double(first.date)) }
            let f = try await link.request(.object(h), timeout: 30)
            let got = try f.decode(MessagesReply.self).messages
            var all = older ? (messages[id] ?? []) : (messages[id]?.filter { $0.id.hasPrefix("local-") } ?? [])
            for m in got where !all.contains(where: { $0.id == m.id }) { all.append(m) }
            messages[id] = all.sorted { $0.date < $1.date }
        } catch { noteError(error, feature: "messages") }
    }

    public func markRead(_ id: String) {
        if let i = threads.firstIndex(where: { $0.id == id }) { threads[i].unread = false }
    }

    /// Sends an SMS. Returns the thread id (new threads get one from the phone).
    @discardableResult
    public func sendSms(to addresses: [String], body: String, threadId: String?) async -> String? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !addresses.isEmpty else { return nil }
        let local = SmsMessage(id: "local-\(UUID().uuidString)", kind: "sms", address: addresses.first, body: text,
                               date: Int64(Date().timeIntervalSince1970 * 1000), box: 4, read: true, parts: nil)
        if let t = threadId { messages[t, default: []].append(local) }
        do {
            let f = try await link.request(["t": "sms.send", "addresses": .array(addresses.map { .string($0) }), "body": .string(text)])
            let tid = f["threadId"]?.string ?? threadId
            if let tid, tid != threadId { messages[tid, default: []].append(local); await loadThreads() }
            return tid
        } catch {
            if let t = threadId, let i = messages[t]?.firstIndex(where: { $0.id == local.id }) { messages[t]?[i].box = 5 }
            noteError(error, feature: "send")
            toast("exclamationmark.triangle", "Could not send: \(error)")
            return nil
        }
    }

    /// Re-sends a failed message from its thread.
    public func retry(_ m: SmsMessage) {
        guard let (tid, _) = messages.first(where: { $0.value.contains { $0.id == m.id } }) else { return }
        messages[tid]?.removeAll { $0.id == m.id }
        let addrs = threads.first { $0.id == tid }?.addresses ?? [m.address].compactMap { $0 }
        Task { await sendSms(to: addrs, body: m.body, threadId: tid) }
    }

    public func loadCalls() async {
        do {
            let f = try await link.request(["t": "call.log.req", "limit": 300], timeout: 30)
            calls = try f.decode(CallLogReply.self).calls
            missing.remove("call")
        } catch { noteError(error, feature: "calls") }
    }

    public func reloadPhotos() async {
        photosLoading = true
        defer { photosLoading = false }
        do {
            let f = try await link.request(["t": "photos.req", "offset": 0, "limit": 240], timeout: 30)
            let r = try f.decode(PhotosReply.self)
            photos = r.items
            photosTotal = r.total
            missing.remove("photo")
        } catch { noteError(error, feature: "photos") }
    }

    public func loadMorePhotos() async {
        guard !photosLoading, photos.count < photosTotal else { return }
        photosLoading = true
        defer { photosLoading = false }
        do {
            let f = try await link.request(["t": "photos.req", "offset": .num(photos.count), "limit": 240], timeout: 30)
            let r = try f.decode(PhotosReply.self)
            let known = Set(photos.map(\.id))
            photos += r.items.filter { !known.contains($0.id) }
            photosTotal = r.total
        } catch { noteError(error, feature: "photos") }
    }

    // MARK: images

    public func cached(_ key: String) -> NSImage? { images.object(forKey: key as NSString) }

    public func thumbnail(_ p: PhotoItem) async -> NSImage? {
        let key = "thumb-\(p.id)"
        if let i = cached(key) { return i }
        guard let f = try? await link.request(["t": "photo.thumb.req", "pid": .string(p.id), "size": 360], timeout: 30),
              let img = NSImage(data: f.body) else { return nil }
        images.setObject(img, forKey: key as NSString)
        return img
    }

    public func original(_ p: PhotoItem, progress: ((Double) -> Void)? = nil) async throws -> URL {
        let u = try await link.requestFile(["t": "photo.full.req", "pid": .string(p.id)], progress: progress)
        return u
    }

    public func mmsImage(_ part: MmsPart) async -> NSImage? {
        let key = "part-\(part.id)"
        if let i = cached(key) { return i }
        guard let f = try? await link.request(["t": "sms.part.req", "partId": .string(part.id)], timeout: 60),
              let img = NSImage(data: f.body) else { return nil }
        images.setObject(img, forKey: key as NSString)
        return img
    }

    public func contactPhoto(_ c: Contact) async -> NSImage? {
        guard c.photo == true else { return nil }
        let key = "contact-\(c.id)"
        if let i = cached(key) { return i }
        guard let f = try? await link.request(["t": "contact.photo.req", "cid": .string(c.id)], timeout: 30),
              let img = NSImage(data: f.body) else { return nil }
        images.setObject(img, forKey: key as NSString)
        return img
    }

    public func setCached(_ img: NSImage, for key: String) { images.setObject(img, forKey: key as NSString) }

    private func requestIcon(_ pkg: String) {
        guard appIcons[pkg] == nil, !iconRequests.contains(pkg) else { return }
        iconRequests.insert(pkg)
        Task {
            if let f = try? await link.request(["t": "app.icon.req", "pkg": .string(pkg)]), let img = NSImage(data: f.body) {
                appIcons[pkg] = img
            }
        }
    }

    public func setIcon(_ img: NSImage, pkg: String) { appIcons[pkg] = img }

    // MARK: contacts

    public func contact(for number: String?) -> Contact? {
        let k = Phone.key(number)
        return k.isEmpty ? nil : contactIndex[k]
    }

    public func contactName(_ number: String?) -> String? { contact(for: number)?.name }

    public func title(for thread: SmsThread) -> String {
        let names = thread.addresses.map { contactName($0) ?? Phone.pretty($0) }
        return names.isEmpty ? "Unknown" : names.joined(separator: ", ")
    }

    // MARK: actions

    public func dismiss(_ n: PhoneNotification) {
        notifications.removeAll { $0.key == n.key }
        notifier?.remove(key: n.key)
        link.send(["t": "notif.dismiss", "key": .string(n.key)])
    }

    public func clearNotifications() {
        for n in visibleNotifications { link.send(["t": "notif.dismiss", "key": .string(n.key)]) }
        notifications.removeAll { !mutedApps.contains($0.pkg) }
        notifier?.removeAll()
    }

    public func perform(_ n: PhoneNotification, action: NotifAction, text: String? = nil) {
        var h: [String: JSON] = ["t": "notif.action", "key": .string(n.key), "action": .string(action.id)]
        if let text { h["text"] = .string(text) }
        Task {
            do {
                _ = try await link.request(.object(h))
                toast("checkmark.circle", text != nil ? "Reply sent" : "\(action.title ?? "Done")")
            } catch { toast("exclamationmark.triangle", "\(error)") }
        }
    }

    public func mute(_ pkg: String) {
        mutedApps.insert(pkg)
        notifier?.removeAll(pkg: pkg, in: notifications)
    }

    public func setMute(_ on: Bool) { link.send(["t": "call.mute", "on": .bool(on)]) }
    public func setHold(_ on: Bool) { link.send(["t": "call.hold", "on": .bool(on)]) }
    public func dtmf(_ digit: String) { link.send(["t": "call.dtmf", "digit": .string(digit)]) }
    public func route(_ r: CallControls.Route) {
        var h: [String: JSON] = ["t": "call.route", "route": .string(r.route)]
        if let a = r.address { h["address"] = .string(a) }
        link.send(.object(h))
    }

    public func answer() { link.send(["t": "call.answer"]) }
    public func decline() { link.send(["t": "call.decline"]) }
    public func hangUp() { link.send(["t": "call.end"]) }

    public func dial(_ number: String) {
        let n = number.filter { "+0123456789*#".contains($0) }
        guard !n.isEmpty else { return }
        Task {
            do {
                _ = try await link.request(["t": "call.dial", "number": .string(n)])
                callState = CallState(state: "dialing", number: n, name: contactName(n), incoming: false, since: Date())
            } catch { noteError(error, feature: "call"); toast("exclamationmark.triangle", "Could not call: \(error)") }
        }
    }

    public func ring(_ on: Bool = true) {
        link.send(["t": "ring", "on": .bool(on)])
        if on { toast("speaker.wave.3", "Ringing \(phoneName)") }
    }

    public func deletePhoto(_ p: PhotoItem) {
        Task {
            do {
                _ = try await link.request(["t": "photo.delete", "pid": .string(p.id)])
                toast("hand.tap", "Confirm the delete on your phone")
            } catch { toast("exclamationmark.triangle", "\(error)") }
        }
    }

    public func sendClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else { return }
        lastClipText = s
        if link.send(["t": "clip", "text": .string(s)]) { toast("doc.on.clipboard", "Clipboard sent to \(phoneName)") }
    }

    private func watchClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        guard clipboardSync, connected else { return }
        let types = pb.types ?? []
        // Respect password managers: skip concealed and transient items.
        let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
        if types.contains(where: { skip.contains($0.rawValue) }) { return }
        guard let s = pb.string(forType: .string), !s.isEmpty, s.count < 200_000, s != lastClipText else { return }
        // Rate limit as a second guard against any loop we have not thought of.
        guard Date().timeIntervalSince(lastClipSent) > 1.5 else { return }
        lastClipText = s
        lastClipSent = Date()
        link.send(["t": "clip", "text": .string(s)])
    }

    // MARK: files

    public func sendFiles(_ urls: [URL]) {
        for u in urls {
            Task {
                do {
                    try await link.transfers.send(file: u)
                    toast("checkmark.circle", "\(u.lastPathComponent) is in Downloads/Tandem on \(phoneName)")
                } catch { toast("exclamationmark.triangle", "\(u.lastPathComponent): \(error)") }
            }
        }
    }

    private func updateTransfer(_ info: TransferInfo) {
        if let i = transfers.firstIndex(where: { $0.id == info.id }) { transfers[i] = info } else { transfers.append(info) }
        if info.finished || info.failed != nil {
            let id = info.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.transfers.removeAll { $0.id == id } }
        }
    }

    private func receivedFile(_ info: TransferInfo) throws -> URL {
        guard let src = info.url else { throw TandemError.remote("no file") }
        let dest = Self.uniqueURL(in: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0], name: info.name)
        do {
            try FileManager.default.moveItem(at: src, to: dest)
        } catch {
            toast("exclamationmark.triangle", "Could not save \(info.name)")
            throw error
        }
        Transfers.discard(src)
        notifier?.postFile(name: info.name, url: dest, from: phoneName)
        toast("arrow.down.circle", "\(info.name) saved to Downloads")
        return dest
    }

    public static func uniqueURL(in dir: URL, name: String) -> URL {
        var u = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            i += 1
        }
        return u
    }

    public func listFiles(_ path: String) async {
        fsLoading = true
        fsError = nil
        defer { fsLoading = false }
        do {
            let f = try await link.request(["t": "fs.list", "path": .string(path)], timeout: 30)
            let r = try f.decode(FsReply.self)
            fsPath = r.path
            fsEntries = r.entries
        } catch {
            let s = "\(error)"
            fsError = s.hasPrefix("permission:") ? "permission" : s
        }
    }

    public func download(_ e: FsEntry) {
        let path = (fsPath as NSString).appendingPathComponent(e.name)
        Task {
            do {
                let tmp = try await link.requestFile(["t": "fs.get", "path": .string(path)])
                let dest = Self.uniqueURL(in: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0], name: e.name)
                try FileManager.default.moveItem(at: tmp, to: dest)
                toast("arrow.down.circle", "\(e.name) saved to Downloads")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch { toast("exclamationmark.triangle", "\(e.name): \(error)") }
        }
    }

    public func saveOriginal(_ p: PhotoItem, to dir: URL? = nil, reveal: Bool = true) async -> URL? {
        do {
            let tmp = try await original(p)
            let folder = dir ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let dest = Self.uniqueURL(in: folder, name: p.name ?? tmp.lastPathComponent)
            try FileManager.default.moveItem(at: tmp, to: dest)
            if reveal { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
            return dest
        } catch {
            toast("exclamationmark.triangle", "Could not download: \(error)")
            return nil
        }
    }

    private func importNewPhotos() async {
        guard connected, autoImport else { return }
        let d = UserDefaults.standard
        var done = Set(d.stringArray(forKey: "importedPhotos") ?? [])
        let since = d.double(forKey: "importSince")
        if since == 0 { d.set(Date().timeIntervalSince1970 * 1000 - 86_400_000, forKey: "importSince") }
        let cutoff = since == 0 ? Date().timeIntervalSince1970 * 1000 - 86_400_000 : since
        let fresh = photos.filter { Double($0.date) >= cutoff && !done.contains($0.id) }.reversed()
        var count = 0
        for p in fresh {
            if await saveOriginal(p, to: Self.importFolder, reveal: false) != nil {
                done.insert(p.id)
                count += 1
                d.set(Array(done), forKey: "importedPhotos")
            }
        }
        if count > 0 { toast("photo.on.rectangle", "Imported \(count) photo\(count == 1 ? "" : "s") to Pictures/Tandem") }
    }

    // MARK: preview data

    public func loadPreview(_ data: PreviewData, offline: Bool = false) {
        isPreview = true
        state = offline ? .waiting : .connected(.lan)
        if link.pairing?.pairedAt == nil, var p = link.pairing { p.pairedAt = Date(); p.save(to: link.storeURL); link.reload() }
        pairingVersion += 1
        status = data.status
        notifications = data.notifications
        threads = data.threads
        messages = data.messages
        contacts = data.contacts
        var idx: [String: Contact] = [:]
        for c in contacts { for n in c.numbers { idx[Phone.key(n.n)] = c } }
        contactIndex = idx
        calls = data.calls
        callState = data.callState
        photos = data.photos
        photosTotal = data.photos.count
        fsEntries = data.files
        fsPath = "/DCIM"
        for (k, v) in data.icons { appIcons[k] = v }
        for (k, v) in data.images { images.setObject(v, forKey: k as NSString) }
    }
}

public struct PreviewData {
    public var status = PhoneStatus()
    public var notifications: [PhoneNotification] = []
    public var threads: [SmsThread] = []
    public var messages: [String: [SmsMessage]] = [:]
    public var contacts: [Contact] = []
    public var calls: [CallEntry] = []
    public var callState: CallState?
    public var photos: [PhotoItem] = []
    public var files: [FsEntry] = []
    public var icons: [String: NSImage] = [:]
    public var images: [String: NSImage] = [:]
    public init() {}
}
