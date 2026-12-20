// Channel view for one input channel or aux input, opened from its scribble strip: name, fader level and live
// meter, then trim, low cut and the 4-band EQ (ProcessingEditor). The sheet tells the Brain which strip it shows
// (mixer.inspect) so values stay fresh while it is open. Writes need mixer.processing; otherwise it is view only.
import SwiftUI
import BoothDesign
import BoothProtocol

struct ChannelDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let strip: MixerStrip

    /// Live strip (name, mute, fader) rather than the one captured when the sheet opened.
    private var live: MixerStrip { model.mixerStrip(strip.kind, strip.index) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    header
                    ProcessingEditor(processing: model.processing(live), hasLowCut: live.kind == .ch,
                                     editable: model.canEditProcessing(live), compact: true) { control, band, value, touch in
                        model.setProcessing(live, control, band: band, value: value, touch: touch)
                    }
                    .padding(12)
                    .background(ConsoleTone.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Palette.hairline, lineWidth: 1))
                    if model.canEditProcessing(live) {
                        Text("Drag a band on the curve to move its frequency and gain. Drag knobs up or down; double-tap resets.")
                            .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                    }
                }
                .padding(Theme.Space.gutter)
            }
            .scrollBounceBehavior(.basedOnSize)
            .boothCanvas()
            .boothNavBar(MixerBank.header(live.kind, live.index))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onAppear { model.inspect(live) }
        .onDisappear { model.inspect(nil) }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(live.name).font(Theme.Font.title).foregroundStyle(Theme.Palette.text).lineLimit(1)
                HStack(spacing: 6) {
                    TagPill(live.muted ? "Muted" : "Open", color: live.muted ? Theme.Palette.warning : Theme.Palette.ready,
                            filled: live.muted)
                    if model.isSoloed(live) { TagPill("Solo", color: Theme.Palette.warning) }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text("FADER").font(.system(size: 9, weight: .bold)).kerning(0.6).foregroundStyle(Theme.Palette.text3)
                LCDReadout(X32Taper.label(model.faderValue(live)), size: 15).frame(width: 96)
            }
            if let level = model.meterLevel(live) {
                HStack(spacing: 2) {
                    LEDMeter(level: level, dark: model.levelsStale, width: 8, segments: 20)
                    MeterScale()
                }
                .frame(height: 64)
            }
        }
    }
}
