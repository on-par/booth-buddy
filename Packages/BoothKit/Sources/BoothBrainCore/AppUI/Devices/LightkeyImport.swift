// Devices -> Lightkey scenes: import a .lightkeyproj project or .lkshow show file, paste cue names, or open a CSV / JSON list. Every path
// shows a preview grouped by page (with counts and rejected rows) before anything reaches the draft config; the
// draft is only saved by the Devices tab's Apply.
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BoothDesign

/// Scene summary + import buttons inside the Lighting device card.
struct LightkeyScenesRow: View {
    @Binding var draft: BrainConfig
    @State private var preview: LightkeyCatalog?
    @State private var pasting = false
    @State private var importError: String?
    @State private var importing = false

    private var pages: Int { Set(draft.lighting.cues.map { $0.page ?? draft.lighting.page }).count }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            HStack(spacing: Theme.Space.xs) {
                Text("Scenes").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                Text("\(draft.lighting.cues.count) scenes · \(pages) \(pages == 1 ? "page" : "pages")")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text)
                Spacer()
                if importing { ProgressView().controlSize(.small) }
                Group {
                    Button("Import Lightkey…") { openShow() }
                    Button("Paste…") { pasting = true }
                    Button("CSV / JSON…") { openList() }
                }
                .disabled(importing)
            }
            if let importError {
                Text(importError).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
            }
        }
        .sheet(isPresented: $pasting) {
            LightkeyPasteSheet { text in
                pasting = false
                preview = LightkeyCatalog.parse(text: text)
            } cancel: { pasting = false }
        }
        .sheet(item: Binding(get: { preview.map(PreviewBox.init) }, set: { if $0 == nil { preview = nil } })) { box in
            LightkeyPreviewSheet(catalog: box.catalog) { replace in
                apply(box.catalog, replace: replace)
                preview = nil
            } cancel: { preview = nil }
        }
    }

    private struct PreviewBox: Identifiable {
        let catalog: LightkeyCatalog
        var id: String { catalog.source + "\(catalog.entries.count)/\(catalog.rejected.count)" }
    }

    private func openShow() {
        let panel = NSOpenPanel()
        panel.title = "Import Lightkey project"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true      // a project may be a package folder when Lightkey is not installed
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        let types = ["lightkeyproj", "lkshow"].compactMap { UTType(filenameExtension: $0) }
        if types.count < 2 { Log("Devices").warn("lightkey import type missing found=\(types.count)") }
        panel.allowedContentTypes = types + [.folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task { @MainActor in
            // Parsing a large project can take a while; keep it off the main thread.
            let result = await Task.detached(priority: .userInitiated) { LightkeyCatalog.parseShow(at: url) }.value
            importing = false
            showResult(result)
        }
    }

    private func showResult(_ result: Result<LightkeyCatalog, LightkeyCatalog.ShowError>) {
        switch result {
        case .success(let c):
            importError = nil
            preview = c
        case .failure(let e):
            Log("Devices").info("lightkey import failed reason=\(e)")
            switch e {
            case .unreadable: importError = "Couldn't open that file."
            case .compressed: importError = "This Lightkey file is compressed. Use Paste or CSV / JSON with the cue names instead."
            case .noCues: importError = "No scenes found in that Lightkey file. Use Paste or CSV / JSON instead."
            }
        }
    }

    private func openList() {
        let panel = NSOpenPanel()
        panel.title = "Import scene list"
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .json, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { Self.readList(url) }.value
            importing = false
            switch result {
            case .success(let c):
                importError = nil
                preview = c
            case .failure(let e):
                importError = e.message
            }
        }
    }

    private struct ListError: Error { let message: String }

    /// Off the main thread: size check, read, and parse of a CSV / JSON / text scene list.
    private nonisolated static func readList(_ url: URL) -> Result<LightkeyCatalog, ListError> {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= LightkeyCatalog.maxListBytes else {
                Log("Devices").warn("scene list refused reason=too_large bytes=\(size)")
                return .failure(ListError(message: "That file is too large for a scene list (4 MB at most)."))
            }
        } catch {
            Log("Devices").warn("scene list size failed file=\(url.pathExtension) error=\(errorCode(error))")
            return .failure(ListError(message: "Couldn't read that file."))
        }
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8) else {
            Log("Devices").warn("scene list read failed file=\(url.pathExtension)")
            return .failure(ListError(message: "Couldn't read that file as text."))
        }
        return .success(LightkeyCatalog.parse(text: text, source: url.lastPathComponent))
    }

    private func apply(_ c: LightkeyCatalog, replace: Bool) {
        let imported = c.cueConfigs(existing: draft.lighting.cues, defaultPage: draft.lighting.page)
        if replace {
            draft.lighting.cues = imported
        } else {
            let ids = Set(draft.lighting.cues.map(\.id))
            draft.lighting.cues += imported.filter { !ids.contains($0.id) }
        }
        draft.lighting.preset = "lightkey"
    }
}

/// Quick paste: "Page: Cue Name" or one cue per line.
private struct LightkeyPasteSheet: View {
    let done: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Paste Lightkey scenes").font(Theme.Font.headline)
            Text("One cue per line. Use \"Page: Cue Name\" to set the page. CSV or JSON also works.")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.Palette.hairlineStrong))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Preview") { done(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Space.m)
        .frame(width: 520)
    }
}

/// Preview grouped by page with counts and rejected rows. Nothing changes until Replace / Add.
private struct LightkeyPreviewSheet: View {
    let catalog: LightkeyCatalog
    let apply: (_ replace: Bool) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Preview: \(catalog.source)").font(Theme.Font.headline).lineLimit(1)
            Text("\(catalog.entries.count) scenes on \(catalog.groups.count) \(catalog.groups.count == 1 ? "page" : "pages")"
                 + (catalog.rejected.isEmpty ? "" : " · \(catalog.rejected.count + catalog.moreRejected) rejected"))
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    ForEach(catalog.groups, id: \.page) { g in
                        HStack {
                            Text(g.page ?? "No page (uses the default page)").font(Theme.Font.callout.weight(.semibold))
                            Spacer()
                            Text("\(g.entries.count)").font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                        }
                        ForEach(g.entries) { e in
                            HStack(spacing: 6) {
                                Text(e.cue).font(Theme.Font.footnote)
                                if LightkeyCatalog.looksDestructive(e.cue) {
                                    TagPill("confirm", color: Theme.Palette.warning)
                                }
                            }
                            .padding(.leading, Theme.Space.s)
                        }
                    }
                    if !catalog.rejected.isEmpty {
                        Divider()
                        Text("Rejected").font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.warning)
                        ForEach(catalog.rejected) { r in
                            Text("\(r.text): \(r.reason)").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 240, maxHeight: 420)
            Text("Scenes are sent as /live/{page}/cue/{cue}/activate. Apply on the Devices tab saves them.")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Add to scenes") { apply(false) }.disabled(catalog.entries.isEmpty)
                Button("Replace scenes") { apply(true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(catalog.entries.isEmpty)
            }
        }
        .padding(Theme.Space.m)
        .frame(width: 560)
    }
}
