// Planning Center credentials (Keychain only, never shown), service type picker and sign-in test.
// Saving credentials writes the Keychain at once; the service type is part of the config and needs Apply.
import SwiftUI
import BoothDesign

struct PlanningCenterFields: View {
    @Binding var serviceTypeId: String?
    @State private var stored = false
    @State private var fromEnv = false
    @State private var replacing = false
    @State private var appId = ""
    @State private var secret = ""
    @State private var message: ProbeResult?
    @State private var confirmRemove = false
    @State private var types: [ServiceTypeInfo] = []
    @State private var loadingTypes = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                Text(stored ? (fromEnv ? "Credentials: stored (environment)" : "Credentials: stored in Keychain")
                            : "Credentials: not stored")
                    .font(Theme.Font.footnote).foregroundStyle(stored ? Theme.Palette.text2 : Theme.Palette.warning)
                Button(stored ? "Replace…" : "Add…") { replacing = true }.disabled(replacing)
                Button("Remove") { confirmRemove = true }.disabled(!stored || fromEnv)
            }
            if replacing {
                HStack(spacing: Theme.Space.xs) {
                    SecureField("App ID", text: $appId).frame(width: 180)
                    SecureField("Secret", text: $secret).frame(width: 180)
                    Button("Save to Keychain") { save() }.disabled(appId.isEmpty || secret.isEmpty)
                    Button("Cancel") { clearFields() }
                }
                .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: Theme.Space.xs) {
                devicesRow("Service type") {
                    Picker("", selection: $serviceTypeId) {
                        Text("Not set").tag(String?.none)
                        ForEach(types) { t in Text(t.name).tag(Optional(t.id)) }
                        if let id = serviceTypeId, !types.contains(where: { $0.id == id }) {
                            Text("ID \(id)").tag(Optional(id))
                        }
                    }
                    .labelsHidden().frame(width: 220)
                }
                Button("Load") { loadTypes() }.disabled(!stored || loadingTypes)
                if loadingTypes { ProgressView().controlSize(.small) }
            }
            HStack(spacing: Theme.Space.xs) {
                ProbeButton(title: "Test") { await DeviceProbe.pcoMe(secrets: SecretStore()) }.disabled(!stored)
                if let m = message {
                    Text(m.text).font(Theme.Font.footnote).foregroundStyle(m.ok ? Theme.Palette.ready : Theme.Palette.warning)
                }
            }
        }
        .onAppear(perform: refresh)
        .confirmationDialog("Remove the Planning Center credentials from this Mac?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                let ok = SecretStore().remove()
                message = ProbeResult(ok: ok, text: ok ? "Removed from Keychain." : "Could not remove from Keychain.")
                refresh()
            }
        }
    }

    private func refresh() {
        let s = SecretStore()
        stored = s.isStored
        fromEnv = s.fromEnvironment
    }

    private func clearFields() {
        appId = ""; secret = ""; replacing = false
    }

    private func save() {
        let ok = SecretStore().save(appId: appId.trimmingCharacters(in: .whitespacesAndNewlines),
                                    secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
        clearFields()
        message = ProbeResult(ok: ok, text: ok ? "Saved to Keychain. Apply to reconnect." : "Could not save to Keychain.")
        refresh()
    }

    private func loadTypes() {
        loadingTypes = true
        Task {
            switch await DeviceProbe.pcoServiceTypes(secrets: SecretStore()) {
            case .success(let t): types = t; message = nil
            case .failure(let f): message = f.result
            }
            loadingTypes = false
        }
    }
}
