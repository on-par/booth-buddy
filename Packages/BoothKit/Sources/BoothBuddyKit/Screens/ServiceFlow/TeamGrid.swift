import SwiftUI
import BoothDesign
import BoothProtocol

struct TeamGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let members = model.snapshot.team.members
        VStack(spacing: Theme.Space.xs) {
            SectionHeader("Team", trailing: "\(members.count) serving · \(model.onlinePeers.count + 1) on Booth Buddy")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.xs), count: 3),
                      spacing: Theme.Space.xs) {
                ForEach(members) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.position).font(Theme.Font.caption.weight(.regular))
                            .foregroundStyle(Theme.Palette.text3).lineLimit(1)
                        Text(m.name).font(Theme.Font.callout.weight(.semibold))
                            .foregroundStyle(Theme.Palette.text).lineLimit(1)
                    }
                    .padding(.horizontal, Theme.Space.xs)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch, alignment: .leading)
                    .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
