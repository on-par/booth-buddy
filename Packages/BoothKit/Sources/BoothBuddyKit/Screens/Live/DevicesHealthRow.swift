// Compact device health from snapshot.devices (welcome + devices.state). Hidden on a Brain that sends none.
import SwiftUI
import BoothProtocol
import BoothDesign

struct DevicesHealthRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let devices = model.snapshot.devices, !devices.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: Theme.Space.xxs) {
                    ForEach(devices) { d in
                        HealthChip(Self.name(d.id), tone: Self.tone(d.state), sim: d.mode == .sim)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Never red: red is reserved for on-air.
    static func tone(_ h: DeviceHealth) -> HealthTone {
        switch h {
        case .ok: return .ok
        case .degraded: return .degraded
        case .unconfirmed: return .unconfirmed
        case .offline: return .offline
        case .disabled: return .disabled
        }
    }

    static func name(_ id: String) -> String {
        switch id {
        case "mixer": return "Mixer"
        case "propresenter": return "ProPresenter"
        case "pco": return "PCO"
        case "atem": return "ATEM"
        case "lighting": return "Lighting"
        case "audio": return "Audio"
        default: return id.capitalized
        }
    }
}
