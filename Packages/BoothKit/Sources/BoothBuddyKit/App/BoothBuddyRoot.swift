// LANE J owns the body. Frozen surface: public init(model:) and init(). STUB.
import SwiftUI
import BoothDesign

public struct BoothBuddyRoot: View {
    @State private var model: AppModel
    @State private var path: [Route] = []

    public init() { _model = State(initialValue: AppModel()) }
    public init(model: AppModel) { _model = State(initialValue: model) }

    public var body: some View {
        NavigationStack(path: $path) {
            CommandCenterView()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .audio: AudioTalkbackView()
                    case .serviceFlow: ServiceFlowView()
                    }
                }
        }
        .environment(model)
        .preferredColorScheme(.dark)
        .tint(Theme.Palette.accent)
    }
}
