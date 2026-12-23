// Update UI: the main-window pill, the Install & Restart control (with the restart confirmation) and the
// Settings > General status rows. Nothing here restarts without an explicit click.
import SwiftUI
import BoothDesign

extension ConsoleStore {
    /// A real console (mixer mode live, not offline) or any online iPhone. Restarting would interrupt either.
    var updateWouldInterrupt: Bool {
        let mixerLive = devices.contains { $0.id == "mixer" && $0.mode == .live && $0.state != .offline && $0.state != .disabled }
        let phones = snapshot.presence.contains { $0.online && $0.role != "console" }
        return mixerLive || phones
    }
}

/// Install & Restart. Asks first when a live mixer or a phone is connected, or when this window cannot tell.
struct UpdateInstallButton: View {
    @ObservedObject var updates: UpdateManager
    let store: ConsoleStore?
    var prominent = true
    @State private var confirm = false

    var body: some View {
        Group {
            if prominent {
                Button("Install & Restart", action: tapped).buttonStyle(ProminentButtonStyle())
            } else {
                Button("Install & Restart", action: tapped)
            }
        }
        .controlSize(.small)
        .disabled(updates.isBusy || updates.available == nil)
        .alert("Restart Booth Brain to update?", isPresented: $confirm) {
            Button("Install & Restart", role: .destructive) { updates.installAndRestart() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Booth Brain will restart briefly. Connected iPhones and the live mixer connection will be interrupted until it is back.")
        }
    }

    private func tapped() {
        if let store, store.isConnected, !store.updateWouldInterrupt {
            updates.installAndRestart()
        } else {
            confirm = true
        }
    }
}

/// Subtle pill in the main window header. Hidden unless an update exists and was not dismissed.
public struct UpdateBanner: View {
    @ObservedObject private var updates = UpdateManager.shared
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }

    public var body: some View {
        if updates.showsBanner, let a = updates.available {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "arrow.down.circle").foregroundStyle(Theme.Palette.accent)
                Text(label(a)).font(Theme.Font.callout)
                    .foregroundStyle(isFailure ? Theme.Palette.warning : Theme.Palette.text)
                    .lineLimit(2)
                Spacer(minLength: Theme.Space.xs)
                if updates.isInstalling {
                    ProgressView().controlSize(.small)
                } else {
                    UpdateInstallButton(updates: updates, store: store)
                    Button { updates.dismissBanner() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide until the next update")
                        .accessibilityLabel("Dismiss update")
                }
            }
            .padding(.horizontal, Theme.Space.s).padding(.vertical, Theme.Space.xxs)
            .background(Theme.Palette.surface2)
        }
    }

    private var isFailure: Bool { if case .installFailed = updates.phase { return true } else { return false } }

    private func label(_ a: UpdateRelease) -> String {
        switch updates.phase {
        case .downloading: return "Downloading v\(a.version)…"
        case .verifying: return "Verifying v\(a.version)…"
        case .restarting: return "Restarting to finish the update…"
        case .installFailed(let m): return "Update failed: \(m)"
        default: return "Update available (v\(a.version))"
        }
    }
}

/// Settings > General: version, last result and Check for Updates.
struct UpdateSettingsSection: View {
    @ObservedObject private var updates = UpdateManager.shared
    let store: ConsoleStore?

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: updates.currentVersionText)
            HStack(spacing: Theme.Space.xs) {
                Button("Check for Updates…") { updates.checkForUpdates() }.disabled(updates.isBusy)
                if updates.isBusy { ProgressView().controlSize(.small) }
                Text(statusText).font(.callout).foregroundStyle(statusColor).lineLimit(2)
                Spacer()
                if updates.available != nil, !updates.isInstalling {
                    UpdateInstallButton(updates: updates, store: store, prominent: false)
                }
            }
        }
    }

    private var statusText: String {
        switch updates.phase {
        case .checking: return "Checking…"
        case .upToDate: return "Booth Brain is up to date."
        case .checkFailed(let m): return "Check failed: \(m)"
        case .downloading: return "Downloading update…"
        case .verifying: return "Verifying update…"
        case .restarting: return "Restarting…"
        case .installFailed(let m): return "Update failed: \(m)"
        case .idle:
            if let a = updates.available { return "Update available (v\(a.version))." }
            return updates.lastChecked == nil ? "Not checked yet." : "Booth Brain is up to date."
        }
    }

    private var statusColor: Color {
        switch updates.phase {
        case .checkFailed, .installFailed: return Theme.Palette.warning
        default: return updates.available != nil ? Theme.Palette.accent : Theme.Palette.text2
        }
    }
}
