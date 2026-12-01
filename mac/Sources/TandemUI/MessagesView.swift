import AppKit
import SwiftUI
import TandemKit

struct MessagesView: View {
    @Environment(PhoneStore.self) private var store
    @State private var selected: String?
    @State private var search = ""
    @State private var composing = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $search).textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                    Button { composing = true; selected = nil } label: { Image(systemName: "square.and.pencil").font(.system(size: 15)) }
                        .buttonStyle(.borderless).help("New message").disabled(!store.connected)
                }
                .padding(12)
                if store.missing.contains("sms") { PermissionNote(feature: "Messages").padding(.horizontal, 12).padding(.bottom, 8) }
                if filtered.isEmpty {
                    EmptyState(symbol: "message", title: store.connected ? "No conversations" : "Messages appear here",
                               detail: store.connected ? "Texts on your phone show up here." : "Connect your phone to see your texts.")
                } else {
                    List(selection: $selected) {
                        ForEach(filtered) { c in
                            Group {
                                switch c {
                                case .sms(let t): ThreadRow(thread: t)
                                case .chat(let chat): ChatRow(chat: chat)
                                }
                            }
                            .tag(c.id)
                            .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(width: 310)
            .background(Brand.card.opacity(0.6))
            Divider()
            Group {
                if composing {
                    NewMessageView { tid in
                        composing = false
                        if let tid { selected = "s:" + tid }
                    }
                } else if let id = selected, id.hasPrefix("s:"), let t = store.threads.first(where: { "s:" + $0.id == id }) {
                    ThreadView(thread: t).id(t.id)
                } else if let id = selected, id.hasPrefix("c:"), let chat = store.chats[String(id.dropFirst(2))] {
                    ChatView(chat: chat).id(chat.id)
                } else {
                    EmptyState(symbol: "bubble.left.and.bubble.right", title: "Pick a conversation",
                               detail: "Replies go out from your phone's own number, as regular texts.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: selected) { _, id in
            guard let id else { return }
            composing = false
            if id.hasPrefix("s:") { store.markRead(String(id.dropFirst(2))) } else { store.markChatRead(String(id.dropFirst(2))) }
        }
        .onAppear { if selected == nil, !composing { selected = store.conversations.first?.id } }
        .onChange(of: store.conversations.first?.id) { _, first in if selected == nil, !composing { selected = first } }
    }

    private var filtered: [Conversation] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.conversations }
        return store.conversations.filter {
            switch $0 {
            case .sms(let t): return store.title(for: t).lowercased().contains(q) || t.snippet.lowercased().contains(q) || t.addresses.joined().contains(q)
            case .chat(let c): return c.title.lowercased().contains(q) || c.messages.contains { $0.text.lowercased().contains(q) }
            }
        }
    }
}

struct ThreadRow: View {
    @Environment(PhoneStore.self) private var store
    let thread: SmsThread

    var body: some View {
        HStack(spacing: 11) {
            ContactAvatar(name: store.title(for: thread), number: thread.addresses.first, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(store.title(for: thread)).font(.system(size: 13, weight: thread.unread ? .bold : .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Fmt.short(thread.when)).font(.caption).foregroundStyle(thread.unread ? Brand.indigo : .secondary)
                }
                HStack(alignment: .top) {
                    Text(thread.snippet.isEmpty ? (thread.hasMms == true ? "Photo" : " ") : thread.snippet)
                        .font(.system(size: 12)).foregroundStyle(thread.unread ? .primary : .secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    if thread.unread {
                        Circle().fill(Brand.indigo).frame(width: 8, height: 8).padding(.top, 4)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .animation(.spring(duration: 0.3), value: thread.unread)
    }
}

struct ThreadView: View {
    @Environment(PhoneStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let thread: SmsThread
    @State private var draft = ""
    @State private var loading = true
    @FocusState private var focused: Bool

    private var list: [SmsMessage] { store.messages[thread.id] ?? [] }
    private var title: String { store.title(for: thread) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ContactAvatar(name: title, number: thread.addresses.first, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline)
                    Text(thread.addresses.map(Phone.pretty).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if thread.addresses.count == 1 {
                    Button { store.dial(thread.addresses[0]) } label: { Image(systemName: "phone") }
                        .buttonStyle(.borderless).help("Call from your phone").disabled(!store.connected)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if list.count >= 80 {
                            Button("Load earlier messages") { Task { await store.loadThread(thread.id, older: true) } }
                                .buttonStyle(.link).padding(.vertical, 8)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
                            if i == 0 || !Calendar.current.isDate(list[i - 1].when, inSameDayAs: m.when) {
                                Text(Fmt.dayHeader(m.when)).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 6)
                            }
                            Bubble(message: m, showTail: i == list.count - 1 || list[i + 1].outgoing != m.outgoing,
                                   sender: thread.addresses.count > 1 && !m.outgoing ? (store.contactName(m.address) ?? Phone.pretty(m.address)) : nil)
                                .id(m.id)
                                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: m.outgoing ? .bottomTrailing : .bottomLeading)), removal: .opacity))
                        }
                        if loading && list.isEmpty { ProgressView().padding(40) }
                        Color.clear.frame(height: 6).id("bottom")
                    }
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.32, bounce: 0.18), value: list.map(\.id))
                }
                .onChange(of: list.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .task { await store.loadThread(thread.id); loading = false; proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Composer(draft: $draft, placeholder: "Text message", enabled: store.connected, recipients: thread.addresses.count) { send() }
                .focused($focused)
        }
        .onAppear { focused = true }
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await store.sendSms(to: thread.addresses, body: text, threadId: thread.id) }
    }
}

struct Composer: View {
    @Binding var draft: String
    let placeholder: String
    let enabled: Bool
    var recipients = 1
    let onSend: () -> Void
    @State private var confirm = false

    private var segments: Int { SmsMath.segments(draft) }
    private var tooLong: Bool { segments > SmsMath.maxSegments }

    private func attempt() {
        guard canSend else { return }
        // Long or multi-recipient texts cost several billed SMS: confirm first.
        if segments > 1 || recipients > 1 { confirm = true } else { onSend() }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
        if segments > 1 || tooLong {
            Text(tooLong ? "Too long: \(segments) texts (limit \(SmsMath.maxSegments))" : "Sends as \(segments) texts\(recipients > 1 ? " to each of \(recipients) people" : "")")
                .font(.caption2).foregroundStyle(tooLong ? Brand.rose : .secondary).padding(.horizontal, 22).padding(.top, 6)
        }
        HStack(alignment: .bottom, spacing: 10) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                .onSubmit { attempt() }
            Button(action: attempt) {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(canSend ? Brand.indigo : Color.secondary.opacity(0.35), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Send (Return)")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(.bar)
        .confirmationDialog("Send \(segments * max(recipients, 1)) texts?", isPresented: $confirm) {
            Button("Send") { onSend() }
        } message: {
            Text(recipients > 1 ? "This goes to \(recipients) people as separate texts, \(segments) each. Your carrier may bill each one." : "This message is long enough to go out as \(segments) texts. Your carrier may bill each one.")
        }
    }

    private var canSend: Bool { enabled && !tooLong && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct Bubble: View {
    @Environment(PhoneStore.self) private var store
    let message: SmsMessage
    let showTail: Bool
    var sender: String? = nil

    var body: some View {
        HStack(alignment: .bottom) {
            if message.outgoing { Spacer(minLength: 80) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 3) {
                if let sender { Text(sender).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 6) }
                ForEach(message.parts?.filter(\.isImage) ?? [], id: \.id) { p in MmsImage(part: p) }
                if !message.body.isEmpty {
                    Text(message.body)
                        .textSelection(.enabled)
                        .font(.system(size: 13.5))
                        .foregroundStyle(message.outgoing ? .white : .primary)
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        .background(message.outgoing ? AnyShapeStyle(Brand.bubbleOut) : AnyShapeStyle(Brand.bubbleIn),
                                    in: BubbleShape(outgoing: message.outgoing, tail: showTail))
                        .opacity(message.pending ? 0.6 : 1)
                }
                if showTail || message.failed {
                    HStack(spacing: 4) {
                        if message.failed {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Brand.rose)
                            Text("Not sent")
                            Button { store.retry(message) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                                .buttonStyle(.bordered).controlSize(.small).tint(Brand.rose)
                                .disabled(!store.connected).help(store.connected ? "Send again" : "Waiting for your phone")
                        }
                        else if message.pending { Text("Sending…") }
                        else { Text(Fmt.time.string(from: message.when)) }
                    }
                    .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 6)
                }
            }
            if !message.outgoing { Spacer(minLength: 80) }
        }
        .padding(.bottom, showTail ? 6 : 0)
    }
}

struct BubbleShape: Shape {
    let outgoing: Bool
    let tail: Bool
    func path(in r: CGRect) -> Path {
        let big: CGFloat = 17, small: CGFloat = tail ? 5 : 17
        let corners: RectangleCornerRadii = outgoing
            ? .init(topLeading: big, bottomLeading: big, bottomTrailing: small, topTrailing: big)
            : .init(topLeading: big, bottomLeading: small, bottomTrailing: big, topTrailing: big)
        return UnevenRoundedRectangle(cornerRadii: corners, style: .continuous).path(in: r)
    }
}

struct MmsImage: View {
    @Environment(PhoneStore.self) private var store
    let part: MmsPart
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onDrag { provider(image) }
                    .contextMenu { Button("Copy Image") { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]) } }
            } else {
                RoundedRectangle(cornerRadius: 14).fill(Brand.bubbleIn).frame(width: 200, height: 150).overlay(ProgressView().controlSize(.small))
            }
        }
        .task { image = await store.mmsImage(part) }
    }

    private func provider(_ img: NSImage) -> NSItemProvider {
        NSItemProvider(object: img)
    }
}

struct NewMessageView: View {
    @Environment(PhoneStore.self) private var store
    let done: (String?) -> Void
    @State private var to = ""
    @State private var picked: [(name: String, number: String)] = []
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("To:").foregroundStyle(.secondary)
                ForEach(picked, id: \.number) { p in
                    HStack(spacing: 4) {
                        Text(p.name)
                        Button { picked.removeAll { $0.number == p.number } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Brand.indigo.opacity(0.12), in: Capsule())
                }
                TextField("Name or number", text: $to).textFieldStyle(.plain)
                    .onSubmit { addTyped() }
                Spacer()
                Button("Cancel") { done(nil) }.buttonStyle(.borderless)
            }
            .padding(16)
            Divider()
            if !matches.isEmpty {
                List(matches, id: \.number) { m in
                    Button { picked.append(m); to = "" } label: {
                        HStack(spacing: 10) {
                            ContactAvatar(name: m.name, number: m.number, size: 28)
                            VStack(alignment: .leading) { Text(m.name); Text(m.number).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            } else {
                EmptyState(symbol: "square.and.pencil", title: "New message", detail: "Type a name from your phone's contacts, or a number.")
            }
            if !to.trimmingCharacters(in: .whitespaces).isEmpty && !typedIsNumber && matches.isEmpty {
                Text("Choose a contact or enter a phone number.").font(.caption).foregroundStyle(Brand.rose)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22)
            }
            Composer(draft: $draft, placeholder: "Text message", enabled: store.connected && (!picked.isEmpty || typedIsNumber), recipients: max(picked.count + (typedIsNumber ? 1 : 0), 1)) {
                addTyped()
                let numbers = picked.map(\.number)
                let text = draft
                draft = ""
                Task { done(await store.sendSms(to: numbers, body: text, threadId: nil)) }
            }
        }
    }

    private var matches: [(name: String, number: String)] {
        let q = to.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var out: [(String, String)] = []
        for c in store.contacts where c.name.lowercased().contains(q) || c.numbers.contains(where: { $0.n.contains(q) }) {
            for n in c.numbers { out.append((c.name, n.n)) }
            if out.count > 30 { break }
        }
        return out
    }

    private var typedIsNumber: Bool {
        let t = to.trimmingCharacters(in: .whitespaces)
        return t.filter(\.isNumber).count >= 3 && t.allSatisfy { "+0123456789 ()-.".contains($0) }
    }

    private func addTyped() {
        let t = to.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.filter(\.isNumber).count >= 3 else { return }
        picked.append((store.contactName(t) ?? t, t))
        to = ""
    }
}

struct ChatRow: View {
    let chat: RcsChat
    var body: some View {
        HStack(spacing: 11) {
            Avatar(name: chat.title, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    Text("RCS").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 3).padding(.vertical, 1)
                        .background(Brand.mint, in: Capsule()).offset(x: 3, y: 2)
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(chat.title).font(.system(size: 13, weight: chat.unread ? .bold : .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Fmt.short(chat.when)).font(.caption).foregroundStyle(chat.unread ? Brand.indigo : .secondary)
                }
                HStack(alignment: .top) {
                    Text(chat.snippet).font(.system(size: 12)).foregroundStyle(chat.unread ? .primary : .secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    if chat.unread { Circle().fill(Brand.indigo).frame(width: 8, height: 8).padding(.top, 4) }
                }
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

/// An RCS conversation rebuilt from notifications. Replies go back through the messaging app as RCS.
struct ChatView: View {
    @Environment(PhoneStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chat: RcsChat
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Avatar(name: chat.title, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.title).font(.headline)
                    Text("RCS chat · from notifications while Tandem runs").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(chat.messages.enumerated()), id: \.element.id) { i, m in
                            if i == 0 || !Calendar.current.isDate(chat.messages[i - 1].when, inSameDayAs: m.when) {
                                Text(Fmt.dayHeader(m.when)).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 6)
                            }
                            let tail = i == chat.messages.count - 1 || chat.messages[i + 1].outgoing != m.outgoing
                            Bubble(message: SmsMessage(id: m.id, kind: "rcs", address: nil, body: m.text, date: m.time, box: m.outgoing ? 2 : 1, read: true, parts: nil),
                                   showTail: tail, sender: chat.group && !m.outgoing ? m.sender : nil)
                                .id(m.id)
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                        Color.clear.frame(height: 6).id("bottom")
                    }
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.32, bounce: 0.18), value: chat.messages.count)
                }
                .onChange(of: chat.messages.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if !store.canReplyChat(chat.id) {
                Text("Reply here while their latest message is still in your phone's notifications.").font(.caption2).foregroundStyle(.secondary).padding(.top, 6)
            }
            Composer(draft: $draft, placeholder: "Chat message", enabled: store.connected && store.canReplyChat(chat.id)) {
                let t = draft
                draft = ""
                store.replyChat(chat.id, text: t)
            }
            .focused($focused)
        }
        .onAppear { focused = true; store.markChatRead(chat.id) }
    }
}
