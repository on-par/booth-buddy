// LANE M owns the body. Frozen surface: public init(). STUB.
import SwiftUI
import BoothDesign

public struct BrainStatusView: View {
    public init() {}
    public var body: some View {
        VStack(spacing: Theme.Space.s) {
            Text("Booth Brain").font(Theme.Font.largeTitle).foregroundStyle(Theme.Palette.text)
            Text("Starting…").foregroundStyle(Theme.Palette.text2)
        }
        .frame(minWidth: 480, minHeight: 360)
        .boothCanvas()
    }
}
