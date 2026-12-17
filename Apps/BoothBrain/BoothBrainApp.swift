// Thin macOS shell. All logic lives in Packages/BoothKit (BoothBrainCore).
import SwiftUI
import BoothBrainCore

@main
struct BoothBrainApp: App {
    @NSApplicationDelegateAdaptor(BrainAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Booth Brain") {
            BrainStatusView()
                .preferredColorScheme(.dark)
        }
        Settings {
            SettingsView()
        }
    }
}

final class BrainAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await BrainRuntime.shared.start() } catch {
                Log("BoothBrainApp").error("brain start failed error=\(errorCode(error))")
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Mute talkback on the console before quitting.
        Task {
            await BrainRuntime.shared.shutdown()
            await MainActor.run { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
