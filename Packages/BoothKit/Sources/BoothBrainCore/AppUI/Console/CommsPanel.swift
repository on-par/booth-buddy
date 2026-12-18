// Comms tab: talkback status + Kill talkback, booth chat, flight recorder, presence.
import SwiftUI
import BoothDesign

public struct CommsPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Comms", stale: !store.isConnected) {
            Card { CommsTalkbackRow(store: store) }
            HStack(alignment: .top, spacing: Theme.Space.s) {
                Card { CommsBoothChat(store: store) }
                Card { CommsPresenceList(store: store) }.frame(width: 260)
            }
            Card { CommsFlightList(store: store) }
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

/// Booth channel plus a direct-message channel per phone (online, or with history), the same ids the phones use.
private struct CommsBoothChat: View {
    let store: ConsoleStore
    @State private var draft = ""
    @State private var sending = false
    @State private var channelId = "booth"

    private var channels: [(id: String, title: String)] {
        var out = [(id: "booth", title: "Booth")]
        for p in store.snapshot.presence where p.clientId != store.link.clientId {
            let id = store.dmChannel(with: p.clientId)
            if p.online || store.chats[id] != nil { out.append((id: id, title: p.name)) }
        }
        return out
    }

    var body: some View {
        let messages = store.chats[channelId] ?? []
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack {
                SectionHeader("Booth chat")
                Picker("To", selection: $channelId) {
                    ForEach(channels, id: \.id) { c in
                        let n = store.unread[c.id] ?? 0
                        Text(n > 0 ? "\(c.title) (\(n))" : c.title).tag(c.id)
                    }
                }
                .fixedSize()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Space.xxs) {
                        if messages.isEmpty {
                            Text("No messages yet").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                        }
                        ForEach(messages) { m in
                            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                                Text(clockText(m.ts)).font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                                Text(m.fromName).font(Theme.Font.label).foregroundStyle(Theme.Palette.text)
                                Text(m.text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .id(m.id)
                        }
                    }
                }
                .frame(height: 220)
                .onChange(of: messages.last?.id) { _, last in
                    if let last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            HStack {
                TextField(channelId == "booth" ? "Message the booth" : "Direct message", text: $draft)
                    .textFieldStyle(.roundedBorder).onSubmit(send)
                Button("Send", action: send).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || sending)
            }
        }
        .onAppear { store.openChat(channelId) }
        .onChange(of: channelId) { _, id in store.openChat(id) }
        .onDisappear { store.openChatId = nil }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespaces)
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
