// LANE L2: Listen-in section (mix selector + toggle).
import SwiftUI
import BoothDesign
import BoothProtocol

struct ListenInSection: View {
    @Environment(AppModel.self) private var model

    private var routeTitle: String {
        let name = model.outputRouteName.trimmingCharacters(in: .whitespaces)
        return "Listen in · " + (name.isEmpty ? "AirPods" : name)
    }

    private var delayText: String {
        guard let ms = model.listenDelayMs else { return "≈0.3 s behind live" }
        let s = (Double(ms) / 100).rounded() / 10
        return "≈\(String(format: "%.1f", s)) s behind live · via \(model.brainName)"
    }

    private var mixName: String { model.selectedMix?.name ?? "selected" }

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            SectionHeader(routeTitle, trailing: "Stereo")
            mixPicker
            toggleRow
        }
    }

    private var mixPicker: some View {
        HStack(spacing: 2) {
            ForEach(model.config.listenMixes) { mix in
                let selected = mix.id == model.selectedMixId
                Button { model.selectMix(mix.id) } label: {
                    Text(mix.name)
                        .font(Theme.Font.callout.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(selected ? Theme.Palette.text : Theme.Palette.text2)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                        .background(selected ? Theme.Palette.surface3 : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.Palette.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.Palette.hairline, lineWidth: 1))
    }

    private var toggleRow: some View {
        let binding = Binding<Bool>(get: { model.listen.active }, set: { model.setListen($0) })
        return Card {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "airpods.gen3")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening to \(mixName) mix")
                        .font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                    if model.outputRouteOK {
                        Text(delayText).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                    } else {
                        Text("Connect AirPods to listen").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
                    }
                }
                Spacer(minLength: Theme.Space.xs)
                Toggle("Listen in", isOn: binding)
                    .labelsHidden()
                    .tint(Theme.Palette.ready)
                    .disabled(!model.outputRouteOK)
            }
            .frame(minHeight: Theme.Size.minTouch)
        }
    }
}
