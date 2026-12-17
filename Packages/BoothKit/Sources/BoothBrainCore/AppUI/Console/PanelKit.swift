// Tiny shared layout helpers for console panels (coordinator-owned). Panels stay in their lane's file.
import SwiftUI
import BoothDesign

/// Panel frame: title row + scrollable content.
public struct PanelScaffold<Content: View>: View {
    let title: String
    let sim: Bool
    let stale: Bool
    let content: Content
    public init(_ title: String, sim: Bool = false, stale: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.sim = sim; self.stale = stale; self.content = content()
    }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.xs) {
                    Text(title).font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
                    if sim { TagPill("SIM", color: Theme.Palette.accent) }
                    if stale { TagPill("STALE", color: Theme.Palette.warning) }
                    Spacer()
                }
                content
            }
            .padding(Theme.Space.m)
            .opacity(stale ? 0.55 : 1)
        }
    }
}

/// Compact card used on the Overview grid.
public struct CompactCard<Content: View>: View {
    let title: String
    let stale: Bool
    let content: Content
    public init(_ title: String, stale: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.stale = stale; self.content = content()
    }
    public var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader(title, trailing: stale ? "stale" : nil)
                content
            }
        }
        .opacity(stale ? 0.55 : 1)
    }
}

extension ConsoleStore {
    /// SIM tag for a device id (LinkID raw value).
    public func isSim(_ deviceId: String) -> Bool {
        devices.first { $0.id == deviceId }?.mode == .sim || snapshot.links.first { $0.id.rawValue == deviceId }?.status == .sim
    }
}

/// "hh:mm:ss" from epoch ms (local time).
public func clockText(_ ms: Int64?) -> String {
    guard let ms else { return "--:--:--" }
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
}
