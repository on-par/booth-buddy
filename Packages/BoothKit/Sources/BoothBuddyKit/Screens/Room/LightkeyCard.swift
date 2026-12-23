// Lightkey on the Room tab: last sent (never "confirmed": the console does not answer), a pinned favorites strip
// (one tap sends; blackout-style cues ask first) and All Scenes: search, page filter, pinned chips, collapsible
// page groups, star to pin. Pins are saved on Booth Brain so every phone sees them.
import SwiftUI
import BoothProtocol
import BoothDesign

struct LightkeyCard: View {
    @Environment(AppModel.self) private var model
    @State private var showAll = false
    @State private var confirmCue: LightCue?

    private var lighting: LightingState { model.snapshot.lighting }
    private var pinned: [LightCue] { Array(lighting.cues.filter { $0.isPinned == true }.prefix(8)) }
    private var allowed: Bool { model.can("lighting") && model.isConnected }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Lightkey", trailing: "\(lighting.cues.count) scenes")
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    lastSent
                    if pinned.isEmpty {
                        Text(lighting.cues.isEmpty ? "No scenes on Booth Brain yet." : "Star scenes in All Scenes to pin them here.")
                            .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Space.xs), GridItem(.flexible(), spacing: Theme.Space.xs)],
                                  spacing: Theme.Space.xs) {
                            ForEach(pinned) { pinnedChip($0) }
                        }
                    }
                    HStack(spacing: Theme.Space.xs) {
                        if lighting.previousConfigured == true {
                            stepButton("Previous", system: "backward.end.fill") { model.previousCue() }
                        }
                        if lighting.nextConfigured ?? true {
                            stepButton("Next", system: "forward.end.fill") { model.nextCue() }
                        }
                        Button { showAll = true } label: {
                            Label("All Scenes", systemImage: "square.grid.3x3")
                                .font(Theme.Font.callout.weight(.semibold))
                                .foregroundStyle(Theme.Palette.onAccent)
                                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                                .background(Theme.Palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(lighting.cues.isEmpty)
                        .opacity(lighting.cues.isEmpty ? 0.4 : 1)
                    }
                }
            }
        }
        .sheet(isPresented: $showAll) { AllScenesSheet() }
        .cueFireConfirm($confirmCue)
    }

    private var lastSent: some View {
        HStack(spacing: Theme.Space.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text("LAST SENT").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
                Text(LightingText.lastTitle(lighting)).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
                if let line = LightingText.sentLine(lighting, offsetMs: model.clockOffsetMs) {
                    Text(line).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            }
            Spacer()
            if let o = lighting.observed {
                Text("MIDI in: \(o.text)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pinnedChip(_ cue: LightCue) -> some View {
        let last = cue.id == lighting.lastCueId
        return Button { fire(cue) } label: {
            HStack(spacing: 6) {
                Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.Palette.warning)
                VStack(alignment: .leading, spacing: 0) {
                    Text(cue.name).font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    if let p = cue.page { Text(p).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .stroke(last ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .accessibilityLabel("Send \(cue.name)\(last ? ", last sent" : "")")
    }

    private func fire(_ cue: LightCue) {
        if cue.confirmBeforeFire == true { confirmCue = cue } else { Haptics.light(); model.triggerCue(cue.id) }
    }

    private func stepButton(_ title: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(Theme.Font.callout.weight(.semibold))
                .foregroundStyle(Theme.Palette.accent)
                .frame(width: 52, height: Theme.Size.minTouch)
                .background(Theme.Palette.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .accessibilityLabel("\(title) cue")
    }
}

extension View {
    /// "Send <cue>?" for blackout-style cues.
    func cueFireConfirm(_ cue: Binding<LightCue?>) -> some View { modifier(CueFireConfirm(cue: cue)) }
}

private struct CueFireConfirm: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var cue: LightCue?
    func body(content: Content) -> some View {
        content.confirmationDialog(cue.map { "Send \($0.name)?" } ?? "",
                                   isPresented: Binding(get: { cue != nil }, set: { if !$0 { cue = nil } }),
                                   titleVisibility: .visible, presenting: cue) { c in
            Button("Send \(c.name)", role: .destructive) { model.triggerCue(c.id); cue = nil }
            Button("Cancel", role: .cancel) { cue = nil }
        } message: { _ in
            Text("This changes the room lighting for everyone.")
        }
    }
}

// MARK: All Scenes

struct AllScenesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var page: String?
    @State private var collapsed: Set<String> = []
    @State private var confirmCue: LightCue?

    private var lighting: LightingState { model.snapshot.lighting }
    private var cues: [LightCue] { lighting.cues }
    /// Pages in first-seen order. Empty = flat A-Z list without page pills.
    private var pages: [String] {
        var seen = Set<String>(), out: [String] = []
        for c in cues { if let p = c.page, seen.insert(p).inserted { out.append(p) } }
        return out
    }
    private var filtered: [LightCue] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return cues.filter { c in
            (page == nil || c.page == page)
                && (q.isEmpty || c.name.localizedCaseInsensitiveContains(q) || (c.page?.localizedCaseInsensitiveContains(q) ?? false))
        }
    }
    private var pinnedCount: Int { cues.filter { $0.isPinned == true }.count }

    var body: some View {
        NavigationStack {
            List {
                if !pages.isEmpty {
                    Section { pagePills }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                if pinnedCount > 0 && query.isEmpty {
                    Section("Pinned · \(pinnedCount)") { pinnedChips }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                if filtered.isEmpty {
                    Text(query.isEmpty ? "No scenes" : "No scenes match \"\(query)\"")
                        .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                        .listRowBackground(Theme.Palette.surface)
                } else if pages.isEmpty {
                    Section {
                        ForEach(filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { row($0) }
                    }
                } else {
                    ForEach(groups, id: \.key) { g in
                        Section {
                            if !collapsed.contains(g.key) { ForEach(g.cues) { row($0) } }
                        } header: {
                            Button {
                                if collapsed.contains(g.key) { collapsed.remove(g.key) } else { collapsed.insert(g.key) }
                            } label: {
                                HStack {
                                    Image(systemName: collapsed.contains(g.key) ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(g.title).textCase(nil)
                                    Spacer()
                                    Text("\(g.cues.count)").font(Theme.Font.footnote.monospacedDigit())
                                }
                                .frame(minHeight: Theme.Size.minTouch)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(g.title), \(g.cues.count) scenes")
                            .accessibilityValue(collapsed.contains(g.key) ? "Collapsed" : "Expanded")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .boothCanvas()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(cues.count) scenes")
            .boothNavBar("All Scenes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .cueFireConfirm($confirmCue)
        .preferredColorScheme(.dark)
    }

    private var groups: [(key: String, title: String, cues: [LightCue])] {
        var out: [(key: String, title: String, cues: [LightCue])] = []
        for p in pages {
            let list = filtered.filter { $0.page == p }
            if !list.isEmpty { out.append((p, p, list)) }
        }
        let loose = filtered.filter { $0.page == nil }
        if !loose.isEmpty { out.append(("\u{0}", "Other", loose.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })) }
        return out
    }

    private var pagePills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.xs) {
                pill("All", selected: page == nil) { page = nil }
                ForEach(pages, id: \.self) { p in pill(p, selected: page == p) { page = p } }
            }
            .padding(.horizontal, Theme.Space.gutter)
        }
        .scrollIndicators(.hidden)
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Pill(title, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var pinnedChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(cues.filter { $0.isPinned == true }) { c in
                    Button { fire(c) } label: { Pill(c.name, systemImage: "star.fill") }
                        .buttonStyle(.plain)
                        .disabled(!model.can("lighting") || !model.isConnected)
                        .accessibilityLabel("Send \(c.name)")
                }
            }
            .padding(.horizontal, Theme.Space.gutter)
        }
        .scrollIndicators(.hidden)
    }

    private func row(_ c: LightCue) -> some View {
        let last = c.id == lighting.lastCueId && (lighting.lastAction == nil || lighting.lastAction == "cue")
        let pinned = c.isPinned == true
        return HStack(spacing: Theme.Space.xs) {
            Button { fire(c) } label: {
                HStack(spacing: Theme.Space.xs) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.name).font(Theme.Font.body).foregroundStyle(Theme.Palette.text).lineLimit(1)
                        if page == nil, let p = c.page, pages.isEmpty || !query.isEmpty {
                            Text(p).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                        }
                    }
                    if c.confirmBeforeFire == true {
                        Image(systemName: "exclamationmark.shield").foregroundStyle(Theme.Palette.warning).font(Theme.Font.footnote)
                    }
                    Spacer(minLength: Theme.Space.xxs)
                    if last, let ms = lighting.lastSentMs {
                        Text("LAST SENT · \(CCFormat.time(brainMs: ms, offsetMs: model.clockOffsetMs))")
                            .font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.Palette.accent)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Theme.Palette.accentSoft, in: Capsule())
                    }
                }
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.can("lighting") || !model.isConnected)
            .accessibilityLabel("Send \(c.name)\(last ? ", last sent, unconfirmed" : "")")
            Button { model.setPinned(cueId: c.id, pinned: !pinned) } label: {
                Image(systemName: pinned ? "star.fill" : "star")
                    .foregroundStyle(pinned ? Theme.Palette.warning : Theme.Palette.text3)
                    .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
            }
            .buttonStyle(.borderless)
            .disabled(!model.isConnected || !model.has("lighting.pins"))
            .accessibilityLabel(pinned ? "Unpin \(c.name)" : "Pin \(c.name)")
        }
        .listRowBackground(Theme.Palette.surface)
    }

    private func fire(_ c: LightCue) {
        if c.confirmBeforeFire == true { confirmCue = c } else { Haptics.light(); model.triggerCue(c.id) }
    }
}
