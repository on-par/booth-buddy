// Quiet two-tone bed per mix for sim listen-in (about -24 dBFS), generated at a fixed rate in stereo.
import Foundation

struct SimToneSource {
    let sampleRate: Int
    private let leftHz: Double
    private let rightHz: Double
    private var sampleIndex: Int = 0
    private let amplitude: Double = 0.063 // -24 dBFS per channel

    /// Each mix gets a distinct pair of tones, derived from its position and id.
    init(mixIndex: Int, mixId: String, sampleRate: Int) {
        self.sampleRate = sampleRate
        let bases: [Double] = [220, 330, 262, 392, 294, 440]
        let b = bases[mixIndex % bases.count]
        let h = Double(mixId.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % 40)
        leftHz = b + h
        rightHz = b * 1.5 + h
    }

    /// Next frame of interleaved stereo PCM16 LE.
    mutating func nextFrame(samples: Int) -> Data {
        var l = [Float](repeating: 0, count: samples)
        var r = [Float](repeating: 0, count: samples)
        let w = 2 * Double.pi / Double(sampleRate)
        for i in 0..<samples {
            let t = Double(sampleIndex + i)
            l[i] = Float(amplitude * sin(w * leftHz * t))
            r[i] = Float(amplitude * sin(w * rightHz * t))
        }
        sampleIndex = (sampleIndex + samples) % (sampleRate * 100)
        return PCM16.interleave([l, r])
    }
}
