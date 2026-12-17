// Binary audio frame. Stable since protocol v1.
//  byte 0     0xBB
//  byte 1     kind (1 listen Brain->phone, 2 talkback phone->Brain)
//  byte 2     channels
//  byte 3     0
//  bytes 4-7  seq, UInt32 big-endian
//  bytes 8-11 sampleRate, UInt32 big-endian
//  then PCM signed 16-bit little-endian, interleaved, exactly 20 ms.
import Foundation

public enum AudioFrameKind: UInt8, Sendable {
    case listen = 1
    case talkback = 2
}

public struct AudioFrame: Equatable, Sendable {
    public static let magic: UInt8 = 0xBB
    public static let headerSize = 12
    public static let frameMs = 20
    public static let talkbackSampleRate = 16000

    public var kind: AudioFrameKind
    public var channels: Int
    public var seq: UInt32
    public var sampleRate: Int
    /// PCM16 LE interleaved payload.
    public var pcm: Data

    public init(kind: AudioFrameKind, channels: Int, seq: UInt32, sampleRate: Int, pcm: Data) {
        self.kind = kind; self.channels = channels; self.seq = seq; self.sampleRate = sampleRate; self.pcm = pcm
    }

    /// Samples per channel in one 20 ms frame at `sampleRate`.
    public static func samplesPerFrame(sampleRate: Int) -> Int { sampleRate * frameMs / 1000 }

    /// Expected payload byte count for a 20 ms frame.
    public static func payloadBytes(sampleRate: Int, channels: Int) -> Int {
        samplesPerFrame(sampleRate: sampleRate) * channels * 2
    }

    public var sampleCount: Int { pcm.count / 2 / max(channels, 1) }

    public func encoded() -> Data {
        var d = Data(capacity: AudioFrame.headerSize + pcm.count)
        d.append(AudioFrame.magic)
        d.append(kind.rawValue)
        d.append(UInt8(clamping: channels))
        d.append(0)
        withUnsafeBytes(of: seq.bigEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(clamping: sampleRate).bigEndian) { d.append(contentsOf: $0) }
        d.append(pcm)
        return d
    }

    /// Parses a binary frame. Returns nil for a bad magic, kind, channel count or truncated header.
    public static func decode(_ data: Data) -> AudioFrame? {
        guard data.count >= headerSize else { return nil }
        let b = [UInt8](data.prefix(headerSize))
        guard b[0] == magic, let kind = AudioFrameKind(rawValue: b[1]), b[2] > 0 else { return nil }
        let seq = UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
        let rate = UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11])
        let pcm = data.count > headerSize ? Data(data.dropFirst(headerSize)) : Data()
        return AudioFrame(kind: kind, channels: Int(b[2]), seq: seq, sampleRate: Int(rate), pcm: pcm)
    }
}
