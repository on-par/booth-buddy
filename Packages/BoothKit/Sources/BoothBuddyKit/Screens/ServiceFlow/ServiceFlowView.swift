import SwiftUI
import BoothDesign
import BoothProtocol

public struct ServiceFlowView: View {
    @Environment(AppModel.self) private var model
    @State private var chat: ChatChannel?
    @State private var showLog = false

    public init() {}

    private var pcoLive: Bool {
        guard let s = model.link(.pco)?.status else { return model.isConnected }
        return s == .connected || s == .sim
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.s) {
                RundownList()
                TeamGrid()
                ChatPills { chat = $0 }
                PrimaryPillButton("Log Moment / Issue", systemImage: "flag", fullWidth: true) { showLog = true }
                FlightRecorderSection()
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.vertical, Theme.Space.s)
        }
        .boothCanvas()
        .navigationTitle("Service Flow")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 6) {
                    StatusDot(pcoLive ? Theme.Palette.ready : Theme.Palette.warning)
                    Text(pcoLive ? "PCO Live" : "PCO offline")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Palette.text2)
                }
            }
        }
        .sheet(item: $chat) { ChatSheet(channel: $0) }
        .sheet(isPresented: $showLog) { LogMomentSheet() }
    }
}

#Preview {
    NavigationStack { ServiceFlowView() }.environment(AppModel(preview: true))
}
