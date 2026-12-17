import SwiftUI
import BoothDesign
import BoothProtocol

func clockString(_ sec: Int) -> String {
    let s = abs(sec)
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct RundownList: View {
    @Environment(AppModel.self) private var model
    @State private var confirmAdvance = false

    private static let startFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm"; return f
    }()

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            Card(padding: Theme.Space.xs) {
                VStack(spacing: 2) {
                    ForEach(model.snapshot.pco.items) { item in row(item) }
                    if model.snapshot.pco.items.isEmpty {
                        Text("No plan loaded").font(Theme.Font.callout)
                            .foregroundStyle(Theme.Palette.text3).padding(Theme.Space.s)
                    }
                }
            }
            controlRow
            HStack(spacing: Theme.Space.xs) {
                Button { model.previousPCO() } label: {
                    Label("Previous", systemImage: "backward.end")
                        .font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                        .background(Theme.Palette.surface2, in: Capsule())
                }
                Button { confirmAdvance = true } label: {
                    Label("Advance", systemImage: "forward.end")
                        .font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                        .background(Theme.Palette.surface2, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .confirmationDialog("Advance to the next item?", isPresented: $confirmAdvance, titleVisibility: .visible) {
                Button("Advance") { model.advancePCO() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// controllerIsMe present: take / release via pco.control. Absent (older Brain): the legacy take row.
    @ViewBuilder private var controlRow: some View {
        let pco = model.snapshot.pco
        switch pco.controllerIsMe {
        case .some(true):
            controlLine("You control PCO Live", button: "Release", hint: "Gives up PCO Live control") {
                model.releasePCOControl()
            }
        case .some(false):
            controlLine(pco.controllerName.map { "Controlled by \($0)" } ?? "No one controls PCO Live",
                        button: "Take control", hint: "Makes this phone the PCO Live controller") {
                model.takePCOControl()
            }
        case .none:
            if let name = pco.controllerName, pco.canControl == false {
                controlLine("Controlled by \(name)", button: "Take control", hint: nil) { model.takePCOControl() }
            }
        }
    }

    private func controlLine(_ text: String, button: String, hint: String?, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            Spacer()
            Button(button, action: action)
                .font(Theme.Font.callout.weight(.semibold))
                .foregroundStyle(Theme.Palette.accent)
                .frame(minWidth: Theme.Size.minTouch, minHeight: Theme.Size.minTouch)
                .contentShape(Rectangle())
                .accessibilityHint(hint ?? "")
        }
        .padding(.horizontal, Theme.Space.xxs)
    }

    private func startText(_ item: PlanItem) -> String {
        guard let ms = item.scheduledStartMs else { return "" }
        return Self.startFmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    @ViewBuilder private func row(_ item: PlanItem) -> some View {
        let done = item.status == .done
        let current = item.status == .current
        HStack(spacing: Theme.Space.xs) {
            Text(startText(item))
                .font(Theme.Font.footnote.monospacedDigit())
                .foregroundStyle(current ? Theme.Palette.accent : Theme.Palette.text3)
                .frame(width: 44, alignment: .leading)
            ZStack {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.text3)
                } else if current {
                    StatusDot(Theme.Palette.live, size: 10)
                } else {
                    Circle().stroke(Theme.Palette.text3, lineWidth: 1.5).frame(width: 8, height: 8)
                }
            }
            .frame(width: 20)
            Text(item.title)
                .font(current ? Theme.Font.headline : Theme.Font.body)
                .foregroundStyle(done ? Theme.Palette.text3 : Theme.Palette.text)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.xxs)
            if current { countdown } else {
                Text(clockString(item.lengthSec))
                    .font(Theme.Font.footnote.monospacedDigit())
                    .foregroundStyle(Theme.Palette.text3)
            }
        }
        .padding(.horizontal, Theme.Space.xs)
        .frame(minHeight: Theme.Size.minTouch)
        .background {
            if current {
                RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Theme.Palette.accentSoft)
                RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                    .stroke(Theme.Palette.accentLine, lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var countdown: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let rem = model.remainingSec() {
                if rem < 0 {
                    Text("+\(clockString(rem)) over").foregroundStyle(Theme.Palette.warning)
                } else {
                    Text("\(clockString(rem)) left").foregroundStyle(Theme.Palette.accent)
                }
            }
        }
        .font(Theme.Font.footnote.weight(.semibold).monospacedDigit())
    }
}
