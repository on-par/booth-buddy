// Command Center (home) screen. Reads AppModel only.
import SwiftUI
import BoothProtocol
import BoothDesign

public struct CommandCenterView: View {
    @Environment(AppModel.self) private var model
    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                topRow
                DevicesHealthRow()
                Text("Command Center")
                    .font(Theme.Font.largeTitle)
                    .foregroundStyle(Theme.Palette.text)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                NowPlayingCard()
                SlidesCard()
                MicChipsRow()
                SwitcherLightingStrip()
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.top, Theme.Space.xs)
            .padding(.bottom, Theme.Space.s)
        }
        .scrollIndicators(.hidden)
        .boothCanvas()
        .safeAreaInset(edge: .bottom, spacing: 0) { CommsBar() }
        .navigationTitle("Live")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var topRow: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(model.snapshot.pco.serviceLabel)
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Palette.text2)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.xs)
            if model.isConnected {
                StatusDot(Theme.Palette.ready)
                Text("\(model.brainName) connected")
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Palette.text2)
                    .lineLimit(1)
            } else {
                StatusDot(Theme.Palette.warning)
                Text("Not connected")
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Palette.text2)
            }
        }
    }
}

/// Formatting helpers shared by the Command Center cards.
enum CCFormat {
    static func clock(_ totalSec: Int) -> String {
        let s = max(0, totalSec)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }
}

#Preview {
    NavigationStack { CommandCenterView() }
        .environment(AppModel(preview: true))
        .preferredColorScheme(.dark)
}
