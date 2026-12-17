// LANE G owns the body. Core Audio device enumeration. Frozen surface: AudioDeviceInfo, AudioDevices.all(),
// AudioDevices.find(uid:), defaultInput/defaultOutput. STUB.
import Foundation

public struct AudioDeviceInfo: Equatable, Sendable, Identifiable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var inputChannels: Int
    public var outputChannels: Int
    public var nominalSampleRate: Double
    public init(uid: String, name: String, inputChannels: Int, outputChannels: Int, nominalSampleRate: Double) {
        self.uid = uid; self.name = name; self.inputChannels = inputChannels
        self.outputChannels = outputChannels; self.nominalSampleRate = nominalSampleRate
    }
}

public enum AudioDevices {
    public static func all() -> [AudioDeviceInfo] { [] }
    public static func find(uid: String) -> AudioDeviceInfo? { nil }
    public static func defaultInput() -> AudioDeviceInfo? { nil }
    public static func defaultOutput() -> AudioDeviceInfo? { nil }
}
