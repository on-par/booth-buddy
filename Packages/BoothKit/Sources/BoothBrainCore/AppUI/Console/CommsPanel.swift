// Comms tab: talkback status + Kill talkback, flight recorder, presence. Booth chat has its own Chat tab.
import SwiftUI
import BoothDesign

public struct CommsPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Comms", stale: !store.isConnected) {
            Card { CommsTalkbackRow(store: store) }
            HStack(alignment: .top, spacing: Theme.Space.s) {
                Card { CommsFlightList(store: store) }
                Card { CommsPresenceList(store: store) }.frame(width: 260)
            }
        }
    }
}

public struct CommsCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            CommsTalkbackRow(store: store)
            // Every channel this console can read, so a phone's direct message to the Mac shows up here too.
            ForEach(store.chats.values.flatMap { $0 }.sorted { $0.ts < $1.ts }.suffix(3)) { m in
                Text((m.channelId == "booth" ? "" : "(direct) ") + "\(m.fromName): \(m.text)")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1)
            }
        }
    }
}

/// Status line (holder, target, elapsed while open) and Kill talkback. Red only when on air.
/// Kill talkback is hidden when talkback is off; a Remote Console whose Host does not send the flag keeps it.
private struct CommsTalkbackRow: View {
    let store: ConsoleStore

    /// Host: the local Brain config (talkback.enabled, with the sim default). Remote: the welcome flag when present.
    private var talkbackOff: Bool {
        if store.isLocalHost { return !BrainRuntime.shared.config.talkbackEnabled }
        if let enabled = store.welcome?.config.talkbackEnabled { return !enabled }
        return false
    }
    var body: some View {
        let ptt = store.snapshot.ptt
        let active = [.opening, .open, .closing].contains(ptt.state)
        HStack(spacing: Theme.Space.xs) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(statusText(ptt))
                    .font(Theme.Font.headline.monospacedDigit())
                    .foregroundStyle(store.onAir ? Theme.Palette.live
                                     : ptt.state == .fault || active ? Theme.Palette.warning : Theme.Palette.text)
                    .lineLimit(1)
            }
            if let armed = store.welcome?.config.talkbackArmed {
                Text(armed ? "armed" : "disarmed").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
            }
            Spacer()
            if !talkbackOff || active {   // never hide it while something is actually open
                Button("Kill talkback") { Task { await store.perform(.pttKill) } }
                    .disabled(!active)
            }
        }
    }

    private func statusText(_ ptt: PTTState) -> String {
        let who = "\(ptt.holderName ?? "?") → \(targetName(ptt.targetId))"
        switch ptt.state {
        case .open:
            let since = ptt.openedAtMs.map { " · \(elapsed(store.brainNowMs() - $0))" } ?? ""
            return (ptt.confirmed ? "ON AIR: " : "Talkback open (unconfirmed): ") + who + since
        case .opening: return "Talkback opening: \(who)"
        case .closing: return "Talkback closing: \(who)"
        case .fault: return "Talkback fault"
        case .idle: return "Talkback idle"
        }
    }

    private func targetName(_ id: String?) -> String {
        guard let id else { return "?" }
        return store.welcome?.config.talkTargets.first { $0.id == id }?.name ?? id
    }

    private func elapsed(_ ms: Int64) -> String {
        let s = max(0, Int(ms / 1000))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Collapsed by default to the newest few entries so the log never crowds the Comms tab; "Show all" expands it.
private struct CommsFlightList: View {
    let store: ConsoleStore
    @State private var note = ""
    @State private var expanded = false
    private static let previewCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Flight recorder", trailing: "\(store.flight.count) today")
            HStack {
                TextField("Note (optional)", text: $note).textFieldStyle(.roundedBorder)
                Button("Log moment") { log(.moment) }
                Button("Log issue") { log(.issue) }
            }
            if store.flight.isEmpty {
                Text("No entries yet").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
            }
            LazyVStack(alignment: .leading, spacing: Theme.Space.xxs) {
                ForEach(store.flight.prefix(expanded ? 200 : Self.previewCount)) { e in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        Text(clockText(e.ts)).font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                        TagPill(e.kind.rawValue, color: e.kind == .issue ? Theme.Palette.warning : Theme.Palette.accent)
                        Text(e.source.rawValue).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
                        Text(e.text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text).lineLimit(2)
                        if let a = e.author { Text(a).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3) }
                        Spacer(minLength: 0)
                    }
                }
            }
            if store.flight.count > Self.previewCount {
                Button(expanded ? "Show less" : "Show all (\(store.flight.count))") { expanded.toggle() }
                    .buttonStyle(.link)
            }
        }
    }

    private func log(_ kind: FlightLogKind) {
        let text = note.trimmingCharacters(in: .whitespaces)
        Task {
            let ack = await store.perform(.flightLog(FlightLog(kind: kind, text: text.isEmpty ? kind.rawValue.capitalized : text)))
            if ack.ok { note = "" }
        }
    }
}

private struct CommsPresenceList: View {
    let store: ConsoleStore
    var body: some View {
        let peers = store.snapshot.presence
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Connected", trailing: "\(peers.filter(\.online).count) online")
            if peers.isEmpty {
                Text("Nobody connected").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
            }
            ForEach(peers) { p in
                HStack(spacing: Theme.Space.xs) {
                    StatusDot(p.online ? Theme.Palette.ready : Theme.Palette.text3)
                        .accessibilityLabel(p.online ? "online" : "offline")
                    Text(p.name).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    Spacer()
                    Text(p.role).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            }
        }
    }
}
