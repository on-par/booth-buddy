// PCM16 helpers shared by Brain and phone.
import Foundation

public enum PCM16 {
    /// Float32 sample (-1...1) to Int16 with clamping.
    @inline(__always) public static func toInt16(_ f: Float) -> Int16 {
        let c = max(-1, min(1, f))
        return Int16(c * 32767)
    }

    @inline(__always) public static func toFloat(_ s: Int16) -> Float { Float(s) / 32768 }

    /// Interleaves channel arrays (equal length) into PCM16 LE bytes.
    public static func interleave(_ channels: [[Float]]) -> Data {
        guard let n = channels.first?.count else { return Data() }
        var out = [Int16](repeating: 0, count: n * channels.count)
        for i in 0..<n {
            for (c, ch) in channels.enumerated() { out[i * channels.count + c] = toInt16(ch[i]).littleEndian }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Decodes PCM16 LE interleaved bytes into per-channel Float arrays.
    public static func deinterleave(_ data: Data, channels: Int) -> [[Float]] {
        let ch = max(channels, 1)
        let count = data.count / 2
        let frames = count / ch
        var out = [[Float]](repeating: [Float](repeating: 0, count: frames), count: ch)
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for i in 0..<frames {
                for c in 0..<ch { out[c][i] = toFloat(Int16(littleEndian: p[i * ch + c])) }
            }
        }
        return out
    }

    /// Mono Float samples to PCM16 LE bytes.
    public static func encodeMono(_ samples: [Float]) -> Data { interleave([samples]) }

    /// Linear resample (adequate for talkback voice). Returns samples at `to` rate.
    public static func resample(_ input: [Float], from: Int, to: Int) -> [Float] {
        guard from != to, from > 0, to > 0, !input.isEmpty else { return input }
        let outCount = Int((Double(input.count) * Double(to) / Double(from)).rounded())
        var out = [Float](repeating: 0, count: outCount)
        let step = Double(from) / Double(to)
        for i in 0..<outCount {
            let x = Double(i) * step
            let i0 = min(Int(x), input.count - 1)
            let i1 = min(i0 + 1, input.count - 1)
            let frac = Float(x - Double(i0))
            out[i] = input[i0] * (1 - frac) + input[i1] * frac
        }
        return out
    }
}

/// Accumulates arbitrary-length chunks and emits exact fixed-size frames (e.g. 20 ms).
public struct FrameAccumulator {
    public let frameSamples: Int
    private var buffers: [[Float]]

    public init(channels: Int, frameSamples: Int) {
        self.frameSamples = frameSamples
        self.buffers = [[Float]](repeating: [], count: channels)
    }

    /// Appends per-channel samples and returns any complete frames (each an array of channels).
    public mutating func append(_ chunk: [[Float]]) -> [[[Float]]] {
        for c in 0..<min(chunk.count, buffers.count) { buffers[c].append(contentsOf: chunk[c]) }
        var frames: [[[Float]]] = []
        while let n = buffers.first?.count, n >= frameSamples {
            frames.append(buffers.map { Array($0.prefix(frameSamples)) })
            for c in 0..<buffers.count { buffers[c].removeFirst(frameSamples) }
        }
        return frames
    }
}
