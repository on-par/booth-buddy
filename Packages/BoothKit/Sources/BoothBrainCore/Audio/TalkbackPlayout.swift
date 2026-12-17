// Talkback playout: 16 kHz mono PCM16 from the phone into ONE output channel of the chosen device.
// The gate is controlled only by TalkbackGuard. Closed gate = nothing plays, frames are dropped.
import Foundation
#if canImport(AVFAudio)
import AVFAudio
#endif
#if os(macOS)
import AudioToolbox
#endif

public final class TalkbackPlayout: TalkbackAudioSink, @unchecked Sendable {
    private let deviceUID: String?
    private let outputChannel: Int
    private let log = Log("TalkbackPlayout")
    private let queue = DispatchQueue(label: "boothbrain.talkback.playout")

    private let lock = NSLock()
    private var gateOpen = false
    private var available = false
    private var droppedClosed = 0

    // Touched on `queue` only.
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var deviceRate = 0
    private var channelCount = 0
    private var queued = 0
    private var generation = 0
    private var playing = false

    private static let frameSec = 0.020
    private static let jitterFrames = 3      // 60 ms
    private static let maxQueuedFrames = 12  // 240 ms cap

    public init(deviceUID: String?, outputChannel: Int) {
        self.deviceUID = deviceUID
        self.outputChannel = outputChannel
    }

    public var isAvailable: Bool { lock.lock(); defer { lock.unlock() }; return available }

    public func start(hub: BrainHub) {
        queue.sync { configureLocked() }
    }

    public func stop() {
        lock.lock(); gateOpen = false; lock.unlock()
        queue.sync {
            player?.stop()
            engine?.stop()
            player = nil; engine = nil; format = nil
            queued = 0; playing = false; generation += 1
        }
        lock.lock(); available = false; lock.unlock()
    }

    public func setGate(open: Bool) {
        lock.lock(); gateOpen = open; lock.unlock()
        if open {
            queue.async { [self] in queued = 0; playing = false; generation += 1 }
        } else {
            // Flush now: any in-flight push sees the flag and the queue block re-checks it.
            queue.sync {
                generation += 1
                player?.stop()
                queued = 0; playing = false
            }
        }
    }

    public func push(frame: AudioFrame) {
        lock.lock()
        let open = gateOpen
        if !open { droppedClosed += 1 }
        lock.unlock()
        guard open else { return }
        queue.async { [self] in play(frame) }
    }

    // MARK: Engine (on queue)

    private func markUnavailable(_ why: String) {
        log.warn("talkback playout unavailable reason=\(why)")
        lock.lock(); available = false; lock.unlock()
    }

    private func configureLocked() {
        #if os(macOS)
        let e = AVAudioEngine()
        let out = e.outputNode
        // Device mode never plays through the system default output (it could be the booth speakers).
        guard let uid = deviceUID else { return markUnavailable("no output device selected") }
        do {
            guard var dev = AudioDevices.deviceID(forUID: uid) else { return markUnavailable("device not found uid=\(uid)") }
            guard let au = out.audioUnit else { return markUnavailable("output unit unavailable") }
            let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            if st != noErr { return markUnavailable("cannot select device status=\(st)") }
        }
        let outFmt = out.inputFormat(forBus: 0)
        guard outFmt.sampleRate > 0, outFmt.channelCount > 0 else { return markUnavailable("no output device") }
        guard outputChannel >= 1, outputChannel <= Int(outFmt.channelCount) else {
            return markUnavailable("output channel \(outputChannel) beyond device channels \(outFmt.channelCount)")
        }
        let n = Int(outFmt.channelCount)
        let fmt: AVAudioFormat
        if n <= 2 {
            guard let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outFmt.sampleRate,
                                        channels: AVAudioChannelCount(n), interleaved: false) else {
                return markUnavailable("format unavailable")
            }
            fmt = f
        } else {
            guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(n)) else {
                return markUnavailable("channel layout unavailable")
            }
            fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outFmt.sampleRate, interleaved: false, channelLayout: layout)
        }
        let p = AVAudioPlayerNode()
        e.attach(p)
        e.connect(p, to: out, format: fmt)
        e.prepare()
        do { try e.start() } catch {
            e.detach(p)
            return markUnavailable("engine start failed \(errorCode(error))")
        }
        engine = e; player = p; format = fmt
        deviceRate = Int(fmt.sampleRate); channelCount = n
        lock.lock(); available = true; lock.unlock()
        log.info("talkback playout ready rate=\(deviceRate) channels=\(n) outputChannel=\(outputChannel)")
        #else
        markUnavailable("unsupported platform")
        #endif
    }

    private func play(_ frame: AudioFrame) {
        // Gate may have closed between push() and now.
        lock.lock(); let open = gateOpen; if !open { droppedClosed += 1 }; lock.unlock()
        guard open, let player, let format, engine?.isRunning == true else { return }
        guard frame.channels >= 1, frame.pcm.count >= 2 else { return }
        if queued >= Self.maxQueuedFrames { return }
        let mono = PCM16.deinterleave(frame.pcm, channels: frame.channels)[0]
        let samples = PCM16.resample(mono, from: frame.sampleRate, to: deviceRate)
        guard !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        for c in 0..<channelCount {
            let dst = data[c]
            if c == outputChannel - 1 {
                samples.withUnsafeBufferPointer { dst.update(from: $0.baseAddress!, count: samples.count) }
            } else {
                dst.update(repeating: 0, count: samples.count)
            }
        }
        queued += 1
        let gen = generation
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                self.queued = max(0, self.queued - 1)
                if self.queued == 0, self.playing { self.player?.pause(); self.playing = false }
            }
        }
        if !playing, queued >= Self.jitterFrames {
            player.play()
            playing = true
        }
    }
}
