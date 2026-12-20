// Root view: Connect screen until a session exists, then the four tabs. Overlays the disconnect banner and the newest
// critical alert. boothbuddy://pair links (system Camera, scanner) connect straight away.
import SwiftUI
import UIKit
import BoothSupport
import BoothDesign
import BoothProtocol

public struct BoothBuddyRoot: View {
    @State private var model: AppModel
    @State private var didScreenshotRoute = false
    @Environment(\.scenePhase) private var scenePhase

    public init() { _model = State(initialValue: AppModel()) }
    public init(model: AppModel) { _model = State(initialValue: model) }

    private var showConnect: Bool {
        switch model.connection {
        case .connected: return false
        case .connecting: return !model.hasSession
        default: return true
        }
    }

    public var body: some View {
        ZStack {
            if showConnect {
                ConnectView()
            } else {
                MainTabView()
            }
        }
        .overlay(alignment: .top) { overlays }
        .confirmationDialog(model.pendingConfirm?.title ?? "", isPresented: confirmShown,
                            titleVisibility: .visible, presenting: model.pendingConfirm) { p in
            Button(p.actionTitle) { model.confirmPending(p) }
            Button("Cancel", role: .cancel) { model.cancelPending() }
        }
        .environment(model)
        .preferredColorScheme(.dark)
        .tint(Theme.Palette.accent)
        .task { model.start() }
        .onOpenURL { model.handleOpenURL($0) }
        .alert("Connect to \(model.pendingPairLink?.name ?? "Booth Brain")?", isPresented: pairLinkShown,
               presenting: model.pendingPairLink) { _ in
            Button("Connect") { model.confirmPairLink() }
            Button("Cancel", role: .cancel) { model.cancelPairLink() }
        } message: { link in
            Text("\(link.host):\(String(link.port))" + (model.isConnected ? "\nThis leaves \(model.brainName)." : ""))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.sceneBecameInactive() } else { model.sceneBecameActive() }
        }
        .onChange(of: model.isConnected, initial: true) { _, connected in
            if connected { applyScreenshotRoute() }
        }
    }

    private var pairLinkShown: Binding<Bool> {
        Binding(get: { model.pendingPairLink != nil }, set: { if !$0 { model.cancelPairLink() } })
    }

    private var confirmShown: Binding<Bool> {
        Binding(get: { model.pendingConfirm != nil }, set: { if !$0 { model.cancelPending() } })
    }

    @ViewBuilder private var overlays: some View {
        VStack(spacing: Theme.Space.xs) {
            if let notice = model.notice {
                Button { model.dismissNotice() } label: {
                    Label(notice, systemImage: "exclamationmark.circle.fill")
                        .font(Theme.Font.callout.weight(.semibold))
                        .foregroundStyle(Theme.Palette.canvas)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.vertical, Theme.Space.xs)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch, alignment: .leading)
                        .background(Theme.Palette.warning, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Dismiss message")
            }
            if let banner = model.banner {
                Label(banner, systemImage: "wifi.slash")
                    .font(Theme.Font.callout.weight(.semibold))
                    .foregroundStyle(Theme.Palette.canvas)
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.vertical, Theme.Space.xs)
                    .frame(maxWidth: .infinity)
                    .background(Theme.Palette.warning, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            }
            if let alert = model.alerts.last(where: { $0.level == .critical }) {
                Button { model.dismissAlert(alert.id) } label: {
                    Label(alert.text, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.Font.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.vertical, Theme.Space.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.Palette.live, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Dismiss alert")
            }
        }
        .padding(.horizontal, Theme.Space.gutter)
        .padding(.top, Theme.Space.xxs)
    }

    private func applyScreenshotRoute() {
        guard !didScreenshotRoute else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-bbRoute"), args.indices.contains(i + 1) else { return }
        didScreenshotRoute = true
        switch args[i + 1] {
        case "audio": model.selectedTab = .audio
        case "serviceFlow", "booth": model.selectedTab = .booth
        case "room": model.selectedTab = .room
        case "chat": model.selectedTab = .chat
        default: break
        }
        if let b = args.firstIndex(of: "-bbBank"), args.indices.contains(b + 1), let bank = MixerBank(rawValue: args[b + 1]) {
            model.selectBank(bank)
        }
        #if targetEnvironment(simulator)
        // Simulator screenshot hook: `-bbOrientation landscape` rotates the scene (there is no rotate in simctl).
        if let o = args.firstIndex(of: "-bbOrientation"), args.indices.contains(o + 1), args[o + 1] == "landscape",
           let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { error in
                Log("Root").warn("orientation request failed error=\(errorCode(error))")
            }
        }
        #endif
    }
}
