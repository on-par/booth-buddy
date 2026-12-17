// LANE J owns the body. STUB.
import SwiftUI
import BoothDesign

public struct ConnectView: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View { Text("Looking for Booth Brain…").foregroundStyle(Theme.Palette.text2) }
}
