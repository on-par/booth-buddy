// LANE L1 owns the body. Frozen surface: public init(). STUB.
import SwiftUI
import BoothDesign

public struct CommandCenterView: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        Text("Command Center").font(Theme.Font.largeTitle).foregroundStyle(Theme.Palette.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity).boothCanvas()
    }
}
