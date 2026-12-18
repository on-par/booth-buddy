// Thin macOS shell. All logic lives in Packages/BoothKit (BoothBrainCore).
// Host role (default) starts the local BrainRuntime; Remote role (-bbRole remote) never does (one Host per booth).
import SwiftUI
import BoothBrainCore

@main
struct BoothBrainApp: App {
    @NSApplicationDelegateAdaptor(BrainAppDelegate.self) private var delegate

    var body: some Scene {
        // One console window: a second window would register a second Host peer with the same client id.
        Window("Booth Brain", id: "console") {
            ConsoleRootView(launch: BrainAppDelegate.launch)
                .preferredColorScheme(.dark)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { UpdateManager.shared.checkForUpdates() }
            }
        }
        Settings {
            SettingsView()
        }
    }
}

final class BrainAppDelegate: NSObject, NSApplicationDelegate {
    static let launch = ConsoleLaunch.current()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One background check ~5 s after launch. It only ever shows a banner; it never restarts the app.
        UpdateManager.shared.scheduleLaunchCheck()
        guard Self.launch.role == .host else { return }
        Task {
            do { try await BrainRuntime.shared.start() } catch {
                Log("BoothBrainApp").error("brain start failed error=\(errorCode(error))")
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.launch.role == .host else { return .terminateNow }
        // Mute talkback on the console before quitting.
        Task {
            await BrainRuntime.shared.shutdown()
            await MainActor.run { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
