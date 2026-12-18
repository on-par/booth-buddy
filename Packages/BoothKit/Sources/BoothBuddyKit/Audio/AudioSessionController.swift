// .playAndRecord + [.allowBluetoothA2DP] only (no HFP, no defaultToSpeaker) so Bluetooth headphones / IEMs stay
// on stereo A2DP while the built-in mic is used for talkback. Wired 3.5 mm, USB-C and Lightning headphones / IEMs
// count as a listening route too. The iPhone speaker is used only after the operator confirms it.
import Foundation
import BoothSupport
#if os(iOS)
import AVFoundation
#endif

public final class AudioSessionController {
    public private(set) var outputRouteOK = true
    public private(set) var outputRouteName = "iPhone"
    public private(set) var isBluetoothRoute = false
    /// Called on the main queue after any route change.
    public var onRouteChange: (() -> Void)?
    /// Called on the main queue when an interruption begins.
    public var onInterruption: (() -> Void)?

    private let log = Log("AudioSession")

    #if os(iOS)
    private var observers: [NSObjectProtocol] = []

    public init() {
        refreshRoute()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let raw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
            self.log.debug("route change reason=\(raw)")
            self.refreshRoute()
            self.onRouteChange?()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            if AVAudioSession.InterruptionType(rawValue: raw) == .began {
                self.log.info("interruption began")
                self.onInterruption?()
            }
        })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    public func activate() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            log.warn("activate failed error=\(errorCode(error))")
            throw error
        }
        refreshRoute()
    }

    /// Routes output to the built-in speaker (true) or back to the default route (false).
    public func setSpeakerOverride(_ on: Bool) {
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
        } catch {
            log.warn("speaker override failed on=\(on) error=\(errorCode(error))")
        }
        refreshRoute()
    }

    public func requestMicPermission(_ done: @escaping (Bool) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    public var micPermissionGranted: Bool? {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return nil
        }
    }

    private func refreshRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        outputRouteName = outputs.first?.portName ?? "iPhone"
        isBluetoothRoute = outputs.contains { [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType) }
        #if targetEnvironment(simulator)
        outputRouteOK = true
        #else
        let okTypes: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio,
                                              .lineOut, .HDMI, .airPlay, .carAudio]
        outputRouteOK = outputs.contains { okTypes.contains($0.portType) }
        #endif
    }
    #else
    public init() {}
    public func activate() throws {}
    public func setSpeakerOverride(_ on: Bool) {}
    public func requestMicPermission(_ done: @escaping (Bool) -> Void) { DispatchQueue.main.async { done(false) } }
    public var micPermissionGranted: Bool? { nil }
    #endif
}
