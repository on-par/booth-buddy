// Listen-in: streams 20 ms stereo PCM16 frames of a chosen mix to each subscribed phone.
// Simulated mode generates tones; real mode taps a capture device (never routed to any output).
import Foundation
#if canImport(AVFAudio)
import AVFAudio
#endif
#if os(macOS)
import AudioToolbox
#endif

public final class ListenInEngine: ListenInService, @unchecked Sendable {
    private let config: BrainConfig.Listen
    private let simulated: Bool
    private let log = Log("ListenIn")
    private let queue = DispatchQueue(label: "boothbrain.listenin")
    private weak var hub: BrainHub?

    // All state below is touched only on `queue`.
    private var clients: [String: String] = [:]   // clientId -> mixId
    private var seqs: [String: UInt32] = [:]
    private var sampleRate = 48000
    private var running = false

    // Sim
    private var timer: DispatchSourceTimer?
    private var tones: [String: SimToneSource] = [:]
    private var simStartNs: UInt64 = 0
    private var simFramesSent: Int = 0

    // Real
    private var engine: AVAudioEngine?
    private var accumulator: FrameAccumulator?
    private var deviceChannels = 0

    public init(config: BrainConfig.Listen, simulated: Bool) {
        self.config = config
        self.simulated = simulated
        if simulated { sampleRate = 48000 }
        else if let d = Self.resolveInput(config.inputDeviceUID), d.nominalSampleRate > 0 {
            sampleRate = Int(d.nominalSampleRate)
        }
    }

    /// Device mode never falls back to the system default input: an unset uid means no device.
    private static func resolveInput(_ uid: String?) -> AudioDeviceInfo? {
        guard let uid else { return nil }
        return AudioDevices.find(uid: uid)
    }

    // MARK: ListenInService

    public func start(hub: BrainHub) {
        self.hub = hub
        if simulated {
            hub.publish(link: LinkStatus(id: .audio, status: .sim, detail: "Audio simulator"))
            return
        }
        #if os(macOS)
        if let uid = config.inputDeviceUID, AudioDevices.find(uid: uid) == nil {
            log.warn("listen input device not found uid=\(uid)")
            hub.publish(link: LinkStatus(id: .audio, status: .offline, detail: "Input device not found"))
        } else if let d = Self.resolveInput(config.inputDeviceUID), d.inputChannels > 0 {
            hub.publish(link: LinkStatus(id: .audio, status: .connected, detail: "Ready: \(d.name)"))
        } else {
            log.warn("listen no input device selected uid=\(config.inputDeviceUID ?? "none")")
            hub.publish(link: LinkStatus(id: .audio, status: .offline, detail: "No input device selected"))
        }
        #else
        hub.publish(link: LinkStatus(id: .audio, status: .offline, detail: "Audio input unsupported"))
        #endif
    }

    public func stop() {
        queue.sync {
            clients.removeAll(); seqs.removeAll()
            haltLocked()
        }
    }

    public func setListener(clientId: String, mixId: String?) -> ListenState {
        queue.sync {
            guard let mixId else {
                removeLocked(clientId)
                return ListenState(active: false, mixId: nil, sampleRate: sampleRate, channels: 2, frameMs: AudioFrame.frameMs)
            }
            guard config.mixes.contains(where: { $0.id == mixId }) else {
                log.warn("listen unknown mix client=\(clientId) mix=\(mixId)")
                removeLocked(clientId)
                return ListenState(active: false, mixId: nil, sampleRate: sampleRate, channels: 2, frameMs: AudioFrame.frameMs)
            }
            clients[clientId] = mixId
            if seqs[clientId] == nil { seqs[clientId] = 0 }
            if !running { beginLocked() }
            return ListenState(active: true, mixId: mixId, sampleRate: sampleRate, channels: 2, frameMs: AudioFrame.frameMs)
        }
    }

    public func removeClient(_ clientId: String) {
        queue.sync { removeLocked(clientId) }
    }

    public var currentFormat: ListenState {
        queue.sync { ListenState(active: !clients.isEmpty, mixId: nil, sampleRate: sampleRate, channels: 2, frameMs: AudioFrame.frameMs) }
    }

    // MARK: Lifecycle (on queue)

    private func removeLocked(_ clientId: String) {
        clients.removeValue(forKey: clientId)
        seqs.removeValue(forKey: clientId)
        if clients.isEmpty { haltLocked() }
    }

    private func beginLocked() {
        running = true
        if simulated { beginSimLocked() } else { beginRealLocked() }
    }

    private func haltLocked() {
        guard running else { return }
        running = false
        if let t = timer { t.cancel(); timer = nil }
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
            engine = nil
        }
        accumulator = nil
    }

    // MARK: Delivery (on queue)

    private func deliver(pcmByMix: [String: Data]) {
        guard let hub else { return }
        for (client, mix) in clients {
            guard let pcm = pcmByMix[mix] else { continue }
            let seq = seqs[client] ?? 0
            seqs[client] = seq &+ 1
            hub.sendBinary(AudioFrame(kind: .listen, channels: 2, seq: seq, sampleRate: sampleRate, pcm: pcm).encoded(), to: client)
        }
    }

    private var activeMixIds: Set<String> { Set(clients.values) }

    // MARK: Simulated

    private func beginSimLocked() {
        sampleRate = 48000
        if tones.isEmpty {
            for (i, m) in config.mixes.enumerated() { tones[m.id] = SimToneSource(mixIndex: i, mixId: m.id, sampleRate: sampleRate) }
        }
        simStartNs = DispatchTime.now().uptimeNanoseconds
        simFramesSent = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.simTick() }
        timer = t
        t.resume()
    }

    private func simTick() {
        guard running else { return }
        let elapsed = DispatchTime.now().uptimeNanoseconds &- simStartNs
        let due = Int(elapsed / 20_000_000) + 1   // first frame immediately
        var guardCount = 0
        while simFramesSent < due && guardCount < 25 {
            simFramesSent += 1; guardCount += 1
            let n = AudioFrame.samplesPerFrame(sampleRate: sampleRate)
            var out: [String: Data] = [:]
            for mix in activeMixIds {
                if var tone = tones[mix] { out[mix] = tone.nextFrame(samples: n); tones[mix] = tone }
            }
            deliver(pcmByMix: out)
        }
        if simFramesSent < due { simFramesSent = due }  // far behind: skip rather than burst forever
    }

    // MARK: Real

    private func failLocked(_ detail: String) {
        log.warn("listen engine failed detail=\(detail)")
        hub?.publish(link: LinkStatus(id: .audio, status: .offline, detail: detail))
        if let e = engine { e.inputNode.removeTap(onBus: 0); e.stop(); engine = nil }
        running = false
    }

    private func beginRealLocked() {
        #if os(macOS)
        let e = AVAudioEngine()
        let input = e.inputNode
        if let uid = config.inputDeviceUID {
            guard var dev = AudioDevices.deviceID(forUID: uid) else { return failLocked("Input device not found") }
            guard let au = input.audioUnit else { return failLocked("Input unit unavailable") }
            let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            if st != noErr { return failLocked("Cannot select input device (\(st))") }
        }
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { return failLocked("No input device") }
        sampleRate = Int(fmt.sampleRate)
        deviceChannels = Int(fmt.channelCount)
        let frameSamples = AudioFrame.samplesPerFrame(sampleRate: sampleRate)
        accumulator = FrameAccumulator(channels: deviceChannels, frameSamples: frameSamples)
        let chans = deviceChannels
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let self, let data = buf.floatChannelData else { return }
            let n = Int(buf.frameLength)
            var chunk: [[Float]] = []
            chunk.reserveCapacity(chans)
            for c in 0..<min(chans, Int(buf.format.channelCount)) {
                chunk.append(Array(UnsafeBufferPointer(start: data[c], count: n)))
            }
            self.queue.async { self.ingest(chunk) }
        }
        e.prepare()
        do { try e.start() } catch {
            input.removeTap(onBus: 0)
            return failLocked("Audio engine failed (\(errorCode(error)))")
        }
        engine = e
        hub?.publish(link: LinkStatus(id: .audio, status: .connected, detail: "Listening (\(sampleRate) Hz, \(deviceChannels) ch)"))
        #else
        failLocked("Audio input unsupported")
        #endif
    }

    private func ingest(_ chunk: [[Float]]) {
        guard running, engine != nil, accumulator != nil else { return }
        let frames = accumulator!.append(chunk)
        for frame in frames {
            var out: [String: Data] = [:]
            let n = frame.first?.count ?? 0
            let zeros = [Float](repeating: 0, count: n)
            for mixId in activeMixIds {
                guard let m = config.mixes.first(where: { $0.id == mixId }) else { continue }
                let l = (m.left >= 1 && m.left <= frame.count) ? frame[m.left - 1] : zeros
                let r = (m.right >= 1 && m.right <= frame.count) ? frame[m.right - 1] : zeros
                out[mixId] = PCM16.interleave([l, r])
            }
            deliver(pcmByMix: out)
        }
    }
}
