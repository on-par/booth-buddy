// Thin iOS shell. All logic lives in Packages/BoothKit (BoothBuddyKit).
import SwiftUI
import BoothBuddyKit

@main
struct BoothBuddyApp: App {
    var body: some Scene {
        WindowGroup {
            BoothBuddyRoot()
                .preferredColorScheme(.dark)
        }
    }
}
