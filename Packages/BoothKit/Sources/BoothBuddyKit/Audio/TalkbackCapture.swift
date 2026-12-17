// Lane K. Input tap -> 16 kHz mono PCM16, 20 ms frames (640 bytes payload).
import Foundation
import BoothProtocol
import BoothSupport
#if os(iOS)
import AVFoundation
#endif

public enum TalkbackCaptureError: Error {
    case noInput
    case formatUnavailable
    case unsupported
}

public final class TalkbackCapture {
    #if os(iOS)
    private let log = Log("TalkbackCapture")
    private let lock = NSLock()
    private var engine: AVAudioEngine?

    public init() {}

    /// onFrame receives PCM16 LE mono payload bytes for one 20 ms frame (no header). Called on an audio thread.
    public func start(onFrame: @escaping (Data) -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            log.warn("no input format")
            throw TalkbackCaptureError.noInput
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioFrame.talkbackSampleRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: hwFormat, to: target) else {
            log.warn("converter unavailable rate=\(Int(hwFormat.sampleRate))")
            throw TalkbackCaptureError.formatUnavailable
        }
        var accumulator = FrameAccumulator(channels: 1, frameSamples: AudioFrame.samplesPerFrame(sampleRate: AudioFrame.talkbackSampleRate))
        let ratio = target.sampleRate / hwFormat.sampleRate

        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [log] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var convError: NSError?
            let status = converter.convert(to: out, error: &convError) { _, inputStatus in
                if supplied { inputStatus.pointee = .noDataNow; return nil }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error {
                log.warn("convert failed error=\(convError.map { errorCode($0) } ?? "unknown")")
                return
            }
            guard out.frameLength > 0, let ch = out.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
            for frame in accumulator.append([samples]) {
                onFrame(PCM16.encodeMono(frame[0]))
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            log.warn("engine start failed error=\(errorCode(error))")
            throw error
        }
        lock.lock(); self.engine = engine; lock.unlock()
    }

    public func stop() {
        lock.lock()
        let e = engine
        engine = nil
        lock.unlock()
        guard let e else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
    }
    #else
    public init() {}
    public func start(onFrame: @escaping (Data) -> Void) throws { throw TalkbackCaptureError.unsupported }
    public func stop() {}
    #endif
}
