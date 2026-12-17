// LANE L2: Audio & Talkback screen. Reads AppModel only.
import SwiftUI
import BoothDesign
import BoothProtocol

public struct AudioTalkbackView: View {
    @Environment(AppModel.self) private var model
    public init() {}

    public var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.m) {
                ListenInSection()
                MicListSection()
                TalkbackCard()
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.vertical, Theme.Space.s)
        }
        .boothCanvas()
        .navigationTitle("Audio & Talkback")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.Palette.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 6) {
                    StatusDot(Theme.Palette.ready)
                    Text("Booth").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

#Preview {
    NavigationStack { AudioTalkbackView() }.environment(AppModel(preview: true))
}
