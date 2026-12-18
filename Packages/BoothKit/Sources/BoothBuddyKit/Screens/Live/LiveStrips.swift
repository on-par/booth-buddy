// LIVE STRIPS row on the Live tab and the Customize Strips sheet (also opened from the Audio tab).
// Chips: input channels and DCAs 1-8, 50 pt, tap to mute / unmute after a confirm. The list is saved on Booth Brain
// (mixer.setLiveStrips) so every phone and the console see the same strips; before anyone customizes it the row
// shows the configured mic channels.
import SwiftUI
import BoothProtocol
import BoothDesign

struct LiveStripsRow: View {
    @Environment(AppModel.self) private var model
    @State private var pending: LiveStripItem?
    @State private var customizing = false

    var body: some View {
        let items = model.liveStripItems
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack {
                SectionHeader("Live strips", trailing: items.isEmpty ? nil : "\(items.count)")
                Button("Edit") { customizing = true }
                    .font(Theme.Font.callout.weight(.semibold))
                    .frame(minWidth: Theme.Size.minTouch, minHeight: Theme.Size.minTouch)
                    .disabled(!model.isConnected)
                    .accessibilityLabel("Edit live strips")
            }
            if items.isEmpty {
                Text("No strips reported yet")
                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                    .padding(.horizontal, Theme.Space.xxs)
            } else if items.count <= 6 {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Space.xs), GridItem(.flexible(), spacing: Theme.Space.xs)],
                          spacing: Theme.Space.xs) {
                    ForEach(items) { chip($0) }
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHGrid(rows: [GridItem(.fixed(50), spacing: Theme.Space.xs), GridItem(.fixed(50), spacing: Theme.Space.xs)],
                              spacing: Theme.Space.xs) {
                        ForEach(items) { chip($0).frame(width: 164) }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .confirmationDialog(pending.map { "\($0.muted ? "Unmute" : "Mute") \($0.name)?" } ?? "",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { item in
            Button(item.muted ? "Unmute" : "Mute", role: item.muted ? nil : .destructive) {
                model.setStrip(item.ref, muted: !item.muted)
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { item in
            Text(item.isDCA ? "Every channel on \(item.ref.label) follows this." : "This changes what the room hears.")
        }
        .sheet(isPresented: $customizing) { CustomizeStripsSheet() }
    }

    private func chip(_ s: LiveStripItem) -> some View {
        let color = s.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button { pending = s } label: {
            HStack(spacing: 8) {
                StatusDot(color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.name).font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(s.ref.label).foregroundStyle(s.isDCA ? Theme.Palette.accent : Theme.Palette.text3)
                        Text("·").foregroundStyle(Theme.Palette.text3)
                        Text(s.muted ? "MUTED" : "OPEN").foregroundStyle(color)
                    }
                    .font(Theme.Font.caption)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .leading)
            .background(Theme.Palette.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .stroke(s.isDCA ? Theme.Palette.accentLine : (s.muted ? Theme.Palette.warning.opacity(0.4) : Theme.Palette.hairline),
                        lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
        .accessibilityLabel("\(s.name), \(s.ref.label), \(s.muted ? "muted" : "open")")
        .accessibilityHint(s.muted ? "Asks, then unmutes" : "Asks, then mutes")
    }
}

/// Cancel / Save. Drag to reorder "Shown on Live"; tap to add DCAs 1-8 or channels 1-32. The talkback strip is locked.
struct CustomizeStripsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [StripRef] = []
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?

    private var talkbackChannel: Int? {
        guard let t = model.talkbackStrip, t.kind == .ch else { return nil }
        return t.index
    }

    var body: some View {
        NavigationStack {
            List {
                Section { banner }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                Section("Shown on Live") {
                    if selected.isEmpty {
                        Text("Nothing selected").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                    }
                    ForEach(selected) { ref in
                        row(ref, checked: true) { selected.removeAll { $0 == ref } }
                    }
                    .onMove { selected.move(fromOffsets: $0, toOffset: $1) }
                }
                Section("DCAs 1-8") {
                    ForEach((1...8).map { StripRef(kind: .dca, index: $0) }.filter { !selected.contains($0) }) { ref in
                        row(ref, checked: false) { selected.append(ref) }
                    }
                }
                Section("Channels / Mics") {
                    ForEach((1...32).map { StripRef(kind: .ch, index: $0) }.filter { !selected.contains($0) }) { ref in
                        if ref.index == talkbackChannel { lockedRow(ref) } else { row(ref, checked: false) { selected.append(ref) } }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .boothCanvas()
            .boothNavBar("Customize Strips")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Save") { save() }.disabled(selected.isEmpty || !model.isConnected)
                    }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            selected = model.liveStripRefs.filter { !($0.kind == .ch && $0.index == talkbackChannel) }
        }
        .preferredColorScheme(.dark)
    }

    private var banner: some View {
        let n = selected.count
        let over = n > 6
        return VStack(alignment: .leading, spacing: 2) {
            Text(n == 0 ? "Pick at least one strip" : "\(n) \(n == 1 ? "strip" : "strips") shown on Live")
                .font(Theme.Font.callout.weight(.semibold))
            if over { Text("Only 6 fit at once; the rest scroll sideways.").font(Theme.Font.footnote) }
            if let error { Text(error).font(Theme.Font.footnote) }
        }
        .foregroundStyle(over || n == 0 || error != nil ? Theme.Palette.warning : Theme.Palette.text2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background((over || n == 0 || error != nil ? Theme.Palette.warning.opacity(0.14) : Theme.Palette.surface),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
    }

    private func row(_ ref: StripRef, checked: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(checked ? Theme.Palette.accent : Theme.Palette.text3)
                    .font(.system(size: 20))
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.stripName(ref)).font(Theme.Font.body).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    Text(ref.label).font(Theme.Font.footnote)
                        .foregroundStyle(ref.kind == .dca ? Theme.Palette.accent : Theme.Palette.text3)
                }
                Spacer()
                if checked { Image(systemName: "line.3.horizontal").foregroundStyle(Theme.Palette.text3) }
            }
            .frame(minHeight: Theme.Size.minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.Palette.surface)
        .accessibilityLabel("\(model.stripName(ref)), \(ref.label)")
        .accessibilityValue(checked ? "Shown on Live" : "Not shown")
        .accessibilityHint(checked ? "Removes it. Drag to reorder." : "Adds it to Live")
    }

    private func lockedRow(_ ref: StripRef) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.Palette.text3).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text("Talkback strip · \(model.stripName(ref))").font(Theme.Font.body).lineLimit(1)
                Text("\(ref.label) · locked, controlled by Booth Brain").font(Theme.Font.footnote)
            }
            .foregroundStyle(Theme.Palette.text3)
        }
        .frame(minHeight: Theme.Size.minTouch)
        .opacity(0.6)
        .listRowBackground(Theme.Palette.surface)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Talkback strip, locked, controlled by Booth Brain")
    }

    private func save() {
        saving = true
        error = nil
        Task { @MainActor in
            let e = await model.saveLiveStrips(selected)
            saving = false
            if let e { error = e } else { dismiss() }
        }
    }
}
