// Chat tab: the Booth channel (selected by default) plus a direct message per peer that is online or has history.
// The selected channel counts as "open" (no unread badge) only while this tab is on screen and the app is active.
import SwiftUI
import BoothDesign
import BoothProtocol

struct ChatChannel: Identifiable, Equatable {
    let id: String
    let title: String
}

struct ChatTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var channelId = "booth"
    @State private var visible = false
    @State private var draft = ""
    @FocusState private var composing: Bool

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f
    }()

    private var channels: [ChatChannel] {
        var out = [ChatChannel(id: "booth", title: "Booth")]
        for p in model.snapshot.presence where p.clientId != model.me.clientId {
            let id = AppModel.dmChannel(model.me.clientId, p.clientId)
            if p.online || model.chats[id] != nil { out.append(ChatChannel(id: id, title: p.name)) }
        }
        return out
    }

    private var messages: [ChatMessage] { model.chats[channelId] ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            channelBar
            Divider().overlay(Theme.Palette.hairline)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Space.s) {
                        if messages.isEmpty {
                            Text(channelId == "booth" ? "No messages yet. Everyone in the booth sees this channel."
                                                      : "No messages yet")
                                .font(Theme.Font.callout)
                                .foregroundStyle(Theme.Palette.text3)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).padding(.top, Theme.Space.l)
                        }
                        ForEach(messages) { msg in
                            bubble(msg).id(msg.id)
                        }
                    }
                    .padding(Theme.Space.gutter)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { scrollToEnd(proxy, animated: false) }
                .onChange(of: messages.last?.id) { _, _ in scrollToEnd(proxy, animated: true) }
                .onChange(of: channelId) { _, _ in scrollToEnd(proxy, animated: false) }
                .onChange(of: composing) { _, on in if on { scrollToEnd(proxy, animated: true) } }
            }
            Divider().overlay(Theme.Palette.hairline)
            composer
        }
        .boothCanvas()
        .boothNavBar("Chat")
        .onAppear { visible = true; open() }
        // Without this the channel stays "open" forever and later messages never raise an unread badge.
        .onDisappear { visible = false; model.closeChat(channelId) }
        .onChange(of: channelId) { old, _ in model.closeChat(old); open() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { open() } }
        .onChange(of: model.isConnected) { _, live in if live { open() } }
        .onChange(of: channels.map(\.id)) { _, ids in if !ids.contains(channelId) { channelId = "booth" } }
    }

    private func open() {
        guard visible, scenePhase == .active else { return }
        model.openChat(channelId)
    }

    private var channelBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(channels) { ch in chip(ch) }
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.vertical, Theme.Space.xs)
        }
    }

    private func chip(_ ch: ChatChannel) -> some View {
        let selected = ch.id == channelId
        let badge = selected ? 0 : (model.unread[ch.id] ?? 0)
        return Button { channelId = ch.id } label: {
            HStack(spacing: 6) {
                Image(systemName: ch.id == "booth" ? "number" : "person")
                Text(ch.title).lineLimit(1)
                if badge > 0 {
                    Text("\(badge)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.canvas)
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                        .background(Theme.Palette.accent, in: Capsule())
                }
            }
            .font(Theme.Font.callout.weight(.medium))
            .foregroundStyle(selected ? Theme.Palette.accent : Theme.Palette.text)
            .padding(.horizontal, Theme.Space.s)
            .frame(minHeight: 36)
            .background(selected ? Theme.Palette.accentSoft : Theme.Palette.surface, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
            .frame(minHeight: Theme.Size.minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(ch.title), \(badge) unread" : ch.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var composer: some View {
        HStack(spacing: Theme.Space.xs) {
            TextField(channelId == "booth" ? "Message the booth" : "Message", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .foregroundStyle(Theme.Palette.text)
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, 10)
                .frame(minHeight: Theme.Size.minTouch)
                .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .focused($composing)
                .submitLabel(.send)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                    .foregroundStyle(canSend ? Theme.Palette.accent : Theme.Palette.text3)
                    .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, Theme.Space.gutter)
        .padding(.vertical, Theme.Space.xs)
    }

    private var canSend: Bool {
        model.isConnected && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, model.isConnected else { return }
        model.sendChat(channelId: channelId, text: t)
        draft = ""
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = messages.last?.id else { return }
        if animated { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
        else { proxy.scrollTo(last, anchor: .bottom) }
    }

    private func bubble(_ msg: ChatMessage) -> some View {
        let mine = msg.fromClientId == model.me.clientId
        return VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(mine ? "You" : msg.fromName).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                Text(Self.timeFmt.string(from: Date(timeIntervalSince1970: Double(msg.ts) / 1000)))
                    .font(Theme.Font.caption.weight(.regular)).foregroundStyle(Theme.Palette.text3)
            }
            Text(msg.text).font(Theme.Font.body).foregroundStyle(Theme.Palette.text)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Theme.Palette.accentSoft : Theme.Palette.surface2,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

#Preview {
    NavigationStack { ChatTabView() }.environment(AppModel(preview: true)).preferredColorScheme(.dark)
}
