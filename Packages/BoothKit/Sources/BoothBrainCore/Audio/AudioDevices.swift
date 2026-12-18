// Core Audio device enumeration. Frozen surface: AudioDeviceInfo, AudioDevices.all(), find(uid:),
// defaultInput(), defaultOutput().
import Foundation
#if os(macOS)
import CoreAudio
#endif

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

#if os(macOS)
public enum AudioDevices {
    public static func all() -> [AudioDeviceInfo] {
        deviceIDs().compactMap { info(for: $0) }
    }

    public static func find(uid: String) -> AudioDeviceInfo? {
        guard let id = deviceID(forUID: uid) else { return nil }
        return info(for: id)
    }

    public static func defaultInput() -> AudioDeviceInfo? {
        defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice).flatMap { info(for: $0) }
    }

    public static func defaultOutput() -> AudioDeviceInfo? {
        defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice).flatMap { info(for: $0) }
    }

    /// Core Audio object id for a device UID, or nil if no such device is present.
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { stringProperty($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    public static func defaultDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        guard st == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func info(for id: AudioDeviceID) -> AudioDeviceInfo? {
        guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let name = stringProperty(id, kAudioObjectPropertyName) ?? uid
        var rate = Float64(0)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate) != noErr { rate = 0 }
        return AudioDeviceInfo(uid: uid, name: name, inputChannels: channelCount(id, kAudioObjectPropertyScopeInput),
                               outputChannels: channelCount(id, kAudioObjectPropertyScopeOutput),
                               nominalSampleRate: rate)
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
        guard st == noErr, let cf else { return nil }
        return cf.takeRetainedValue() as String
    }

    private static func channelCount(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
#else
public enum AudioDevices {
    public static func all() -> [AudioDeviceInfo] { [] }
    public static func find(uid: String) -> AudioDeviceInfo? { nil }
    public static func defaultInput() -> AudioDeviceInfo? { nil }
    public static func defaultOutput() -> AudioDeviceInfo? { nil }
}
#endif
