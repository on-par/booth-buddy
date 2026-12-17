import SwiftUI
import BoothDesign
import BoothProtocol

struct ChatChannel: Identifiable, Equatable {
    let id: String
    let title: String
}

struct ChatPills: View {
    @Environment(AppModel.self) private var model
    let open: (ChatChannel) -> Void

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            pill(ChatChannel(id: "booth", title: "Booth"), badge: model.unread["booth"] ?? 0)
            ForEach(Array(model.onlinePeers.prefix(2))) { peer in
                let id = AppModel.dmChannel(model.me.clientId, peer.clientId)
                pill(ChatChannel(id: id, title: peer.name), badge: model.unread[id] ?? 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pill(_ ch: ChatChannel, badge: Int) -> some View {
        Button { open(ch) } label: {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left")
                Text(ch.title).lineLimit(1)
            }
            .font(Theme.Font.callout.weight(.medium))
            .foregroundStyle(Theme.Palette.text)
            .padding(.horizontal, Theme.Space.s)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
            .background(Theme.Palette.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .stroke(Theme.Palette.hairline, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text("\(badge)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.canvas)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Theme.Palette.accent, in: Circle())
                        .offset(x: 6, y: -6)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(ch.title), \(badge) unread" : ch.title)
    }
}
