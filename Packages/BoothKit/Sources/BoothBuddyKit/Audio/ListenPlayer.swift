// Lane K. Plays listen-in frames through AVAudioEngine with a small jitter buffer.
import Foundation
import BoothProtocol
import BoothSupport
#if os(iOS)
import AVFoundation
#endif

public final class ListenPlayer {
    #if os(iOS)
    private static let startThreshold = 3
    private static let maxQueued = 10
    private static let keepOnOverflow = 6

    private let log = Log("ListenPlayer")
    private let queue = DispatchQueue(label: "booth.listen.player")
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var sampleRate = 0
    private var channels = 0
    /// Scheduled but not yet played buffers, oldest first.
    private var pending: [AVAudioPCMBuffer] = []
    private var generation = 0
    private var playing = false
    private var warnedMismatch = false

    public init() {}

    public func start(format: ListenState) {
        queue.async { [self] in
            teardown()
            guard format.sampleRate > 0, format.channels > 0,
                  let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(format.sampleRate),
                                          channels: AVAudioChannelCount(format.channels), interleaved: false) else {
                log.warn("bad listen format rate=\(format.sampleRate) ch=\(format.channels)")
                return
            }
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: fmt)
            do {
                try engine.start()
            } catch {
                log.warn("engine start failed error=\(errorCode(error))")
                return
            }
            self.engine = engine; self.player = player; self.format = fmt
            sampleRate = format.sampleRate; channels = format.channels
            warnedMismatch = false
        }
    }

    public func enqueue(_ frame: AudioFrame) {
        queue.async { [self] in
            guard let player, let format else { return }
            let bytesPerFrame = 2 * channels
            guard frame.sampleRate == sampleRate, frame.channels == channels,
                  !frame.pcm.isEmpty, frame.pcm.count % bytesPerFrame == 0 else {
                if !warnedMismatch {
                    warnedMismatch = true
                    log.warn("frame format mismatch rate=\(frame.sampleRate) ch=\(frame.channels) bytes=\(frame.pcm.count)")
                }
                return
            }
            let planes = PCM16.deinterleave(frame.pcm, channels: channels)
            let n = planes[0].count
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let dst = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(n)
            for c in 0..<channels {
                planes[c].withUnsafeBufferPointer { src in
                    if let base = src.baseAddress { dst[c].update(from: base, count: n) }
                }
            }

            schedule(buffer, on: player)
            if pending.count > ListenPlayer.maxQueued {
                // AVAudioPlayerNode cannot drop single buffers: reset and keep only the newest few.
                let keep = Array(pending.suffix(ListenPlayer.keepOnOverflow))
                log.debug("overflow queued=\(pending.count) dropped=\(pending.count - keep.count)")
                generation += 1
                player.stop()
                pending.removeAll()
                playing = false
                for b in keep { schedule(b, on: player) }
            }
            if !playing && pending.count >= ListenPlayer.startThreshold {
                player.play()
                playing = true
            }
        }
    }

    public func stop() {
        queue.async { [self] in teardown() }
    }

    public var bufferedMs: Int {
        queue.sync { pending.count * AudioFrame.frameMs }
    }

    // MARK: Queue-confined helpers

    private func schedule(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        pending.append(buffer)
        let gen = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async { self?.played(generation: gen) }
        }
    }

    private func played(generation gen: Int) {
        guard gen == generation, !pending.isEmpty else { return }
        pending.removeFirst()
        if pending.isEmpty && playing {
            // Underrun: pause and wait for the start threshold again.
            player?.pause()
            playing = false
            log.debug("underrun, rebuffering")
        }
    }

    private func teardown() {
        generation += 1
        player?.stop()
        engine?.stop()
        if let player { engine?.detach(player) }
        engine = nil; player = nil; format = nil
        pending.removeAll()
        playing = false
    }
    #else
    public init() {}
    public func start(format: ListenState) {}
    public func enqueue(_ frame: AudioFrame) {}
    public func stop() {}
    public var bufferedMs: Int { 0 }
    #endif
}
