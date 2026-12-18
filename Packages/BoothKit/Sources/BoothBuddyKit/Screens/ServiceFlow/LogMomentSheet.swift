import SwiftUI
import BoothDesign
import BoothProtocol

struct LogMomentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: FlightLogKind = .moment
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.s) {
                Picker("Kind", selection: $kind) {
                    Text("Moment").tag(FlightLogKind.moment)
                    Text("Issue").tag(FlightLogKind.issue)
                }
                .pickerStyle(.segmented)

                TextField(kind == .issue ? "What went wrong?" : "What happened?", text: $text, axis: .vertical)
                    .lineLimit(4...8)
                    .foregroundStyle(Theme.Palette.text)
                    .padding(Theme.Space.s)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                    .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))

                PrimaryPillButton("Save", fullWidth: true) {
                    guard !trimmed.isEmpty else { return }
                    model.logFlight(kind: kind, text: trimmed)
                    dismiss()
                }
                .opacity(trimmed.isEmpty ? 0.4 : 1)
                .disabled(trimmed.isEmpty)
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.gutter)
            .boothCanvas()
            .navigationTitle("Log Moment / Issue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}
