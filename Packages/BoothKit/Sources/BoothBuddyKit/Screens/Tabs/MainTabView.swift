// Connected shell: five tabs (Live, Audio, Room, Booth, Chat), each with its own NavigationStack. Nothing floats over the
// tabs: Listen In / Hold to Talk sit inline in the Live and Audio content (InlineComms). The selected tab lives in
// AppModel, so a brief disconnect (which keeps the session) never resets it.
import SwiftUI
import BoothDesign
import BoothProtocol

struct MainTabView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        TabView(selection: $m.selectedTab) {
            NavigationStack { LiveTabView() }
                .tabItem { Label("Live", systemImage: "dot.radiowaves.left.and.right") }
                .tag(BoothTab.live)
            NavigationStack { AudioTabView() }
                .tabItem { Label("Audio", systemImage: "slider.vertical.3") }
                .tag(BoothTab.audio)
            NavigationStack { RoomTabView() }
                .tabItem { Label("Room", systemImage: "lightbulb") }
                .tag(BoothTab.room)
            NavigationStack { ServiceFlowView() }
                .tabItem { Label("Booth", systemImage: "person.2") }
                .tag(BoothTab.booth)
            NavigationStack { ChatTabView() }
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                .badge(model.selectedTab == .chat ? 0 : model.unreadTotal)
                .tag(BoothTab.chat)
        }
        .toolbarBackground(Theme.Palette.surface, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
    }
}

extension View {
    /// Shared nav bar look for the Audio, Room, Booth and Chat tabs.
    func boothNavBar(_ title: String) -> some View {
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.Palette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

/// Formatting helpers shared by the tab cards.
enum CCFormat {
    static func clock(_ totalSec: Int) -> String {
        let s = max(0, totalSec)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    /// "HH:mm:ss" for a Brain-clock epoch ms, shown in local time.
    static func time(brainMs: Int64, offsetMs: Int64) -> String {
        timeFormatter.string(from: Date(timeIntervalSince1970: Double(brainMs - offsetMs) / 1000))
    }

    static func time(_ date: Date) -> String { timeFormatter.string(from: date) }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()
}

#Preview {
    MainTabView()
        .environment(AppModel(preview: true))
        .preferredColorScheme(.dark)
}
