// Service tab: PCO Live rundown, current item with elapsed time, Previous/Next, and who controls PCO Live.
import SwiftUI
import BoothDesign

public struct ServicePanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Service", sim: store.isSim("pco"), stale: store.pcoStale) {
            ServiceNow(store: store)
            ServiceAdvance(store: store)
            ServiceControl(store: store)
            Divider().overlay(Theme.Palette.hairline)
            ServiceRundown(store: store)
        }
    }
}

public struct ServiceCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack {
                Text(store.snapshot.pco.serviceLabel).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                Spacer()
                if store.isSim("pco") { TagPill("SIM", color: Theme.Palette.accent) }
            }
            ServiceNow(store: store)
            ServiceAdvance(store: store)
            Text(store.pcoControllerLine).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
        }
        .opacity(store.pcoStale ? 0.55 : 1)
    }
}

extension ConsoleStore {
    /// PCO state cannot be trusted: Host disconnected, or the Brain lost Planning Center.
    var pcoStale: Bool {
        guard isConnected else { return true }
        let link = snapshot.links.first { $0.id == .pco }?.status
        return link == .offline || link == .connecting
    }

    /// Someone other than the Brain account controls PCO Live.
    var pcoOtherControls: Bool { snapshot.pco.controllerId != nil && snapshot.pco.controllerIsMe != true }

    var pcoControllerLine: String {
        let pco = snapshot.pco
        if pco.controllerIsMe == true { return "You control PCO Live" }
        if pco.controllerId != nil || pco.controllerName != nil { return "Controlled by \(pco.controllerName ?? "someone else")" }
        return "Nobody controls PCO Live"
    }
}

/// "4:05" or "1:02:03".
private func durationText(_ seconds: Int) -> String {
    let s = max(0, seconds)
    let (h, m, r) = (s / 3600, s / 60 % 60, s % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
}

/// Current item, elapsed against its length.
struct ServiceNow: View {
    let store: ConsoleStore
    var body: some View {
        let pco = store.snapshot.pco
        let current = pco.items.first { $0.id == pco.currentItemId }
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(current?.title ?? "No current item").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
            if let current, let start = pco.liveStartMs {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let elapsed = Int((store.brainNowMs() - start) / 1000)
                    let over = current.lengthSec > 0 && elapsed > current.lengthSec
                    Text("\(durationText(elapsed)) of \(durationText(current.lengthSec))")
                        .font(Theme.Font.callout.monospacedDigit())
                        .foregroundStyle(over ? Theme.Palette.warning : Theme.Palette.text2)
                }
            }
        }
    }
}

/// Previous / Next with expectItemId = the item on screen. A moved plan is refused, never advanced twice.
struct ServiceAdvance: View {
    let store: ConsoleStore
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        let pco = store.snapshot.pco
        let idx = pco.currentIndex
        let blocked = busy || !store.isConnected || !store.can("pco") || store.pcoOtherControls
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            HStack {
                Button { send(.previous) } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(blocked || (idx ?? 0) <= 0)
                Button { send(.next) } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(blocked || idx.map { $0 >= pco.items.count - 1 } ?? pco.items.isEmpty)
            }
            if store.pcoOtherControls {
                Text("Take control to move the plan").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            } else if let note {
                Text(note).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
            }
        }
    }

    private func send(_ direction: Direction) {
        let expect = store.snapshot.pco.currentItemId
        busy = true; note = nil
        Task {
            let ack = await store.perform(.pcoAdvance(PCOAdvance(direction: direction, expectItemId: expect,
                                                                 atMs: store.brainNowMs())))
            busy = false
            guard !ack.ok else { return }
            note = ack.code == AckCode.staleState.rawValue ? "Plan changed, try again" : (ack.error ?? ack.code ?? "Not sent")
        }
    }
}

/// Controller line, Take control (confirmed when someone else controls) and Release.
struct ServiceControl: View {
    let store: ConsoleStore
    @State private var busy = false
    @State private var confirmFrom: String?
    @State private var note: String?

    var body: some View {
        let pco = store.snapshot.pco
        let mine = pco.controllerIsMe == true
        let blocked = busy || !store.isConnected || !store.can("pco")
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            HStack {
                Text(store.pcoControllerLine).font(Theme.Font.callout)
                    .foregroundStyle(mine ? Theme.Palette.ready : Theme.Palette.text)
                Spacer()
                if mine {
                    Button("Release") { run(.release, confirmed: false) }.disabled(blocked)
                } else {
                    Button("Take control") { run(.take, confirmed: false) }.disabled(blocked || pco.canControl == false)
                }
            }
            if pco.canControl == false {
                Text("This Planning Center account may not control PCO Live").font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Palette.text3)
            }
            if let note { Text(note).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning) }
        }
        .confirmationDialog("Take PCO Live control from \(confirmFrom ?? "someone else")?",
                            isPresented: Binding(get: { confirmFrom != nil }, set: { if !$0 { confirmFrom = nil } }),
                            titleVisibility: .visible) {
            Button("Take control") { run(.take, confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will no longer advance the plan.")
        }
    }

    private func run(_ action: PCOControlAction, confirmed: Bool) {
        busy = true; note = nil
        Task {
            let ack = await store.perform(.pcoControl(PCOControl(action: action, confirmed: confirmed ? true : nil)))
            busy = false
            if ack.code == AckCode.confirmRequired.rawValue && !confirmed {
                confirmFrom = store.snapshot.pco.controllerName ?? "someone else"
            } else if !ack.ok {
                note = ack.error ?? ack.code ?? "Not sent"
            }
        }
    }
}

/// Every plan item with status and length; the current one highlighted.
struct ServiceRundown: View {
    let store: ConsoleStore
    var body: some View {
        let pco = store.snapshot.pco
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            if pco.items.isEmpty {
                Text("No plan items").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
            }
            ForEach(Array(pco.items.enumerated()), id: \.element.id) { i, item in
                let current = item.status == .current
                HStack(spacing: Theme.Space.xs) {
                    Text("\(i + 1)").font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                        .frame(width: 22, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.title).font(item.kind == .header ? Theme.Font.label : Theme.Font.body)
                            .foregroundStyle(item.status == .done ? Theme.Palette.text3 : Theme.Palette.text)
                        if let detail = item.detail {
                            Text(detail).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                        }
                    }
                    Spacer()
                    if item.lengthSec > 0 {
                        Text(durationText(item.lengthSec)).font(Theme.Font.footnote.monospacedDigit())
                            .foregroundStyle(Theme.Palette.text2)
                    }
                    Text(item.status.rawValue.uppercased()).font(Theme.Font.caption)
                        .foregroundStyle(current ? Theme.Palette.accent : Theme.Palette.text3)
                        .frame(width: 72, alignment: .trailing)
                }
                .padding(.vertical, Theme.Space.xxs).padding(.horizontal, Theme.Space.xs)
                .background(current ? Theme.Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
