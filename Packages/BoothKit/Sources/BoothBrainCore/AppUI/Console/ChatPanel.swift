// Chat tab: the Booth channel (open by default) plus a direct-message channel per phone or console that is online
// or has history. Channel ids match the phones and ChatStore ("booth", "dm:<a>:<b>").
import SwiftUI
import BoothDesign

public struct ChatPanel: View {
    let store: ConsoleStore
    @State private var channelId = "booth"
    @State private var draft = ""
    @State private var sending = false

    public init(store: ConsoleStore) { self.store = store }

    private var channels: [(id: String, title: String, online: Bool?)] {
        var out: [(id: String, title: String, online: Bool?)] = [(id: "booth", title: "Booth", online: nil)]
        for p in store.snapshot.presence where p.clientId != store.link.clientId {
            let id = store.dmChannel(with: p.clientId)
            if p.online || store.chats[id] != nil { out.append((id: id, title: p.name, online: p.online)) }
        }
        return out
    }

    private var title: String { channels.first { $0.id == channelId }?.title ?? "Booth" }

    public var body: some View {
        HStack(spacing: 0) {
            channelList
                .frame(width: 200)
            Divider()
            thread
        }
        .opacity(store.isConnected ? 1 : 0.55)
        .onAppear { store.openChat(channelId) }
        .onChange(of: channelId) { _, id in store.openChat(id) }
        .onDisappear { store.openChatId = nil }
    }

    private var channelList: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text("Chat").font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
                .padding(.bottom, Theme.Space.xs)
            ForEach(channels, id: \.id) { c in
                let selected = c.id == channelId
                let n = selected ? 0 : (store.unread[c.id] ?? 0)
                Button { channelId = c.id } label: {
                    HStack(spacing: Theme.Space.xs) {
                        if let online = c.online {
                            StatusDot(online ? Theme.Palette.ready : Theme.Palette.text3)
                        } else {
                            Image(systemName: "number").foregroundStyle(Theme.Palette.text2)
                        }
                        Text(c.title).font(Theme.Font.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(Theme.Palette.text).lineLimit(1)
                        Spacer(minLength: 0)
                        if n > 0 {
                            Text("\(n)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.canvas)
                                .padding(.horizontal, 6).frame(minWidth: 18, minHeight: 18)
                                .background(Theme.Palette.accent, in: Capsule())
                        }
                    }
                    .padding(.horizontal, Theme.Space.xs).padding(.vertical, 6)
                    .background(selected ? Theme.Palette.surface2 : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(Theme.Space.m)
    }

    private var thread: some View {
        let messages = store.chats[channelId] ?? []
        return VStack(spacing: 0) {
            HStack {
                Text(channelId == "booth" ? "# Booth" : title).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                Spacer()
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Space.s) {
                        if messages.isEmpty {
                            Text(channelId == "booth" ? "No messages yet. Everyone in the booth sees this channel."
                                                      : "No messages yet")
                                .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                                .frame(maxWidth: .infinity).padding(.top, Theme.Space.l)
                        }
                        ForEach(messages) { m in bubble(m).id(m.id) }
                    }
                    .padding(Theme.Space.m)
                }
                .onAppear { if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
                .onChange(of: messages.last?.id) { _, last in
                    if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
            Divider()
            HStack(spacing: Theme.Space.xs) {
                TextField(channelId == "booth" ? "Message the booth" : "Message \(title)", text: $draft)
                    .textFieldStyle(.roundedBorder).onSubmit(send)
                Button("Send", action: send)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
            .padding(Theme.Space.m)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bubble(_ m: ChatMessage) -> some View {
        let mine = m.fromClientId == store.link.clientId
        return VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(mine ? "You" : m.fromName).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                Text(clockText(m.ts)).font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
            }
            Text(m.text).font(Theme.Font.body).foregroundStyle(Theme.Palette.text)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Theme.Palette.accentSoft : Theme.Palette.surface2,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                .frame(maxWidth: 520, alignment: mine ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        Task {
            // Keep the draft on failure; the store already raised an alert for it.
            let ack = await store.perform(.chatSend(ChatSend(channelId: channelId, text: text, clientMsgId: UUID().uuidString)))
            if ack.ok { draft = "" }
            sending = false
        }
    }
}
