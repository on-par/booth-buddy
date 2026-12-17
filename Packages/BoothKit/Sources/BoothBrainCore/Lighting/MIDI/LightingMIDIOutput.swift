// Send-only MIDI output for lighting cues: CoreMIDI to ONE named destination, or an in-process recorder in sim mode.
import Foundation
import CoreMIDI
import BoothProtocol
import BoothSupport

/// One MIDI 1.0 channel-voice message as sent or observed. channel is 1-16.
public struct MIDIEvent: Codable, Equatable, Sendable {
    public var kind: String
    public var channel: Int
    public var data1: Int
    public var data2: Int
    public var atMs: Int64

    public init(bytes: [UInt8], atMs: Int64) {
        let status = bytes.first ?? 0
        switch status & 0xF0 {
        case 0x90: kind = (bytes.count > 2 && bytes[2] == 0) ? "noteOff" : "noteOn"
        case 0x80: kind = "noteOff"
        case 0xB0: kind = "cc"
        case 0xC0: kind = "program"
        default: kind = String(format: "status%02X", status & 0xF0)
        }
        channel = Int(status & 0x0F) + 1
        data1 = bytes.count > 1 ? Int(bytes[1] & 0x7F) : 0
        data2 = bytes.count > 2 ? Int(bytes[2] & 0x7F) : 0
        self.atMs = atMs
    }

    public var text: String {
        switch kind {
        case "noteOn", "noteOff": return "\(kind == "noteOn" ? "Note on" : "Note off") ch \(channel) note \(data1) vel \(data2)"
        case "cc": return "CC ch \(channel) #\(data1) = \(data2)"
        case "program": return "Program ch \(channel) \(data1)"
        default: return "\(kind) ch \(channel) \(data1) \(data2)"
        }
    }
}

protocol LightingMIDIOutput: AnyObject {
    /// Sends one 3-byte channel-voice message. Throws ServiceError if it could not be handed to the destination.
    func send(_ bytes: [UInt8]) throws
    func stop()
}

/// Sim output: records every message instead of sending it. Needs no CoreMIDI.
final class SimMIDIOutput: LightingMIDIOutput, @unchecked Sendable {
    private let lock = SimpleLock()
    private var events: [MIDIEvent] = []

    func send(_ bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        if events.count >= 500 { events.removeFirst(events.count - 499) }
        events.append(MIDIEvent(bytes: bytes, atMs: nowMs()))
    }

    func sent() -> [MIDIEvent] { lock.lock(); defer { lock.unlock() }; return events }
    func reset() { lock.lock(); events.removeAll(); lock.unlock() }
    func stop() {}
}

enum CoreMIDIEndpoints {
    static func name(_ obj: MIDIObjectRef) -> String? {
        var cf: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &cf) == noErr, let s = cf?.takeRetainedValue() else {
            return nil
        }
        return s as String
    }

    static func destination(named n: String) -> MIDIEndpointRef? {
        (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first { name($0) == n }
    }

    static func source(named n: String) -> MIDIEndpointRef? {
        (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first { name($0) == n }
    }
}

/// CoreMIDI output to the one destination whose display name matches. The endpoint is looked up per send, so a
/// device plugged in after boot works. UNVERIFIED on hardware (timing of the note-off, endpoint display names).
final class CoreMIDIOutput: LightingMIDIOutput, @unchecked Sendable {
    private let destinationName: String
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let log = Log("LightingMIDI")

    init(destinationName: String) {
        self.destinationName = destinationName
        var st = MIDIClientCreateWithBlock("Booth Brain Lighting" as CFString, &client, nil)
        if st == noErr { st = MIDIOutputPortCreate(client, "Lighting out" as CFString, &port) }
        if st != noErr { log.warn("coremidi output setup failed status=\(st)") }
    }

    func send(_ bytes: [UInt8]) throws {
        guard port != 0, bytes.count == 3 else { throw ServiceError("MIDI output unavailable") }
        guard let dest = CoreMIDIEndpoints.destination(named: destinationName) else {
            log.warn("midi destination missing name_len=\(destinationName.count)")
            throw ServiceError("MIDI destination \(destinationName) not found")
        }
        // MIDI 1.0 channel voice as a Universal MIDI Packet (message type 2, group 0).
        var word: UInt32 = 0x2000_0000 | UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])
        var list = MIDIEventList()
        let st = withUnsafeMutablePointer(to: &list) { lp -> OSStatus in
            let pkt = MIDIEventListInit(lp, ._1_0)
            _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &word)
            return MIDISendEventList(port, dest, lp)
        }
        if st != noErr {
            log.warn("midi send failed status=\(st)")
            throw ServiceError("MIDI send failed (\(st))")
        }
    }

    func stop() {
        if client != 0 { MIDIClientDispose(client); client = 0; port = 0 }
    }
}
