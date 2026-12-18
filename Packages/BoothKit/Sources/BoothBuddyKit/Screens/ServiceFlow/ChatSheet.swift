import SwiftUI
import BoothDesign
import BoothProtocol

struct ChatSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channel: ChatChannel
    @State private var draft = ""

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f
    }()

    private var messages: [ChatMessage] { model.chats[channel.id] ?? [] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Theme.Space.s) {
                            if messages.isEmpty {
                                Text("No messages yet").font(Theme.Font.callout)
                                    .foregroundStyle(Theme.Palette.text3)
                                    .frame(maxWidth: .infinity).padding(.top, Theme.Space.l)
                            }
                            ForEach(messages) { msg in
                                bubble(msg).id(msg.id)
                            }
                        }
                        .padding(Theme.Space.gutter)
                    }
                    .onAppear { scrollToEnd(proxy, animated: false) }
                    .onChange(of: messages.count) { _, _ in scrollToEnd(proxy, animated: true) }
                }
                Divider().overlay(Theme.Palette.hairline)
                HStack(spacing: Theme.Space.xs) {
                    TextField("Message", text: $draft)
                        .textFieldStyle(.plain)
                        .foregroundStyle(Theme.Palette.text)
                        .padding(.horizontal, Theme.Space.s)
                        .frame(minHeight: Theme.Size.minTouch)
                        .background(Theme.Palette.surface2, in: Capsule())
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
                .padding(Theme.Space.gutter)
            }
            .boothCanvas()
            .navigationTitle(channel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
        .onAppear { model.openChat(channel.id) }
        // Without this the channel stays "open" forever and later Mac/booth messages never raise an unread badge.
        .onDisappear { model.closeChat(channel.id) }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        model.sendChat(channelId: channel.id, text: t)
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
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Theme.Palette.accentSoft : Theme.Palette.surface2,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}
