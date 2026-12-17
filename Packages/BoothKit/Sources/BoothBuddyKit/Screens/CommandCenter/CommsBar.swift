// Persistent bottom bar: Listen In toggle and Hold to Talk.
import SwiftUI
import BoothProtocol
import BoothDesign

struct CommsBar: View {
    @Environment(AppModel.self) private var model
    @State private var pressing = false

    private var armed: Bool { model.config.talkbackArmed }

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            listenPill
            talkPill
        }
        .padding(.horizontal, Theme.Space.gutter)
        .padding(.vertical, Theme.Space.xs)
        .background(.ultraThinMaterial.opacity(0.9))
        .background(Theme.Palette.canvas.opacity(0.85))
        .overlay(alignment: .top) { Rectangle().fill(Theme.Palette.hairline).frame(height: 1) }
    }

    // MARK: Listen In

    private var listenPill: some View {
        let on = model.listen.active
        let routeOK = model.outputRouteOK
        let mix = model.selectedMix?.name ?? model.listen.mixId ?? "mix"
        return Button { model.setListen(!on) } label: {
            HStack(spacing: 8) {
                Image(systemName: "airpodspro")
                    .foregroundStyle(on ? Theme.Palette.accent : Theme.Palette.text2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Listen In").font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text)
                    Text(routeOK ? (on ? "On · \(mix)" : "Off") : "Connect AirPods")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(on && routeOK ? Theme.Palette.accent : Theme.Palette.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.s - 2)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.commsBar, alignment: .leading)
            .background(on && routeOK ? Theme.Palette.accentSoft : Theme.Palette.surface2, in: Capsule())
            .overlay(Capsule().stroke(on && routeOK ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!routeOK && !on)
        .opacity(!routeOK && !on ? 0.5 : 1)
        .accessibilityLabel("Listen In, \(on ? "on" : "off")")
    }

    // MARK: Hold to Talk

    private var talkPill: some View {
        let ui = model.pttUI
        let onAir = ui == .onAir
        let target = model.selectedTarget?.name ?? "Talk"
        let title: String
        let subtitle: String?
        switch ui {
        case .idle: title = "Hold to Talk"; subtitle = target
        case .opening: title = "Opening…"; subtitle = target
        case .onAir: title = "ON AIR · \(target)"; subtitle = nil
        case .closing: title = "Closing…"; subtitle = target
        case .denied(let r): title = r.plainText; subtitle = nil
        }
        return HStack(spacing: 8) {
            Image(systemName: onAir ? "waveform" : "mic.fill")
            VStack(alignment: .leading, spacing: 1) {
                Text(armed ? title : "Not armed")
                    .font(Theme.Font.callout.weight(.bold)).lineLimit(2).minimumScaleFactor(0.75)
                if armed, let subtitle {
                    Text(subtitle).font(Theme.Font.footnote).lineLimit(1).opacity(0.7)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(onAir ? Color.white : Theme.Palette.canvas)
        .padding(.horizontal, Theme.Space.s)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.commsBar, alignment: .leading)
        .background(onAir ? Theme.Palette.live : Color.white, in: Capsule())
        .opacity(armed ? 1 : 0.4)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard armed, !pressing else { return }
                    pressing = true
                    model.pttPress()
                }
                .onEnded { _ in
                    guard pressing else { return }
                    pressing = false
                    model.pttRelease()
                }
        )
        .allowsHitTesting(armed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(armed ? title : "Talkback not armed")
        .accessibilityHint("Press and hold to talk")
    }
}
