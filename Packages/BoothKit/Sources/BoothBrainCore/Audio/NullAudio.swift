// Audio stand-ins for audio.mode sim and off. Neither ever touches CoreAudio.
import Foundation

/// audio.mode sim: accepts and drops talkback frames (the console is simulated too). Always available.
public final class SimTalkbackSink: TalkbackAudioSink, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) {}
    public func stop() {}
    public func setGate(open: Bool) {}
    public func push(frame: AudioFrame) {}
    public var isAvailable: Bool { true }
}

/// audio.mode off (control-only Host): never available, so talkback is refused.
public final class OffTalkbackSink: TalkbackAudioSink, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) {}
    public func stop() {}
    public func setGate(open: Bool) {}
    public func push(frame: AudioFrame) {}
    public var isAvailable: Bool { false }
}

/// audio.mode off: listen-in is disabled.
public final class OffListenService: ListenInService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) {
        hub.publish(link: LinkStatus(id: .audio, status: .disabled, detail: "Audio off (control-only Host)"))
    }
    public func stop() {}
    public func setListener(clientId: String, mixId: String?) -> ListenState {
        if mixId != nil { Log("ListenIn").info("listen refused client=\(clientId.prefix(8)) reason=audio_off") }
        return ListenState(active: false)
    }
    public func removeClient(_ clientId: String) {}
    public var currentFormat: ListenState { ListenState(active: false) }
}
