// ATEM UDP packet framing, command parsers and the few write commands Booth Brain sends.
//
// Ported from the public MIT-licensed Sofie atem-connection project
// (github.com/Sofie-Automation/sofie-atem-connection); see THIRD_PARTY_NOTICES.md.
// Layouts below were cross-checked against upstream source (atemSocketChild.ts and the individual command files),
// not against a real switcher. Anything not cross-checked against upstream is marked UNVERIFIED.
import Foundation

enum ATEMPacket {
    static let headerSize = 12

    /// Flag bits as they appear in byte 0 (upstream stores them in the top 5 bits, shifted down by 3).
    static let flagAckRequest: UInt8 = 0x08      // reliable: receiver must ACK (upstream PacketFlag.AckRequest 0x01)
    static let flagNewSession: UInt8 = 0x10      // hello / hello reply (NewSessionId 0x02)
    static let flagRetransmit: UInt8 = 0x20      // IsRetransmit 0x04
    static let flagRetransmitRequest: UInt8 = 0x40 // RetransmitRequest 0x08
    static let flagAckReply: UInt8 = 0x80        // AckReply 0x10

    static let maxPacketId = 1 << 15

    /// Fixed 20-byte hello (upstream COMMAND_CONNECT_HELLO): bytes 0-3 = 10 14 53 ab, byte 9 = 3a, byte 12 = 01.
    static let hello: [UInt8] = [0x10, 0x14, 0x53, 0xab, 0, 0, 0, 0, 0, 0x3a, 0, 0, 0x01, 0, 0, 0, 0, 0, 0, 0]

    /// 12-byte ACK: 80 0c <session u16> <acked id u16 at bytes 4-5> then zeros.
    static func ack(session: UInt16, ackedId: UInt16) -> [UInt8] {
        [0x80, 0x0c, UInt8(session >> 8), UInt8(session & 0xff), UInt8(ackedId >> 8), UInt8(ackedId & 0xff),
         0, 0, 0, 0, 0, 0]
    }

    /// Reliable packet (upstream sendPacket): AckRequest flag | total length in bytes 0-1, session at 2-3,
    /// our own packet id at 10-11, bytes 4-9 zero, then the serialized commands.
    static func reliable(session: UInt16, packetId: UInt16, body: [UInt8]) -> [UInt8] {
        let len = headerSize + body.count
        var b = [UInt8](repeating: 0, count: headerSize)
        b[0] = flagAckRequest | UInt8((len >> 8) & 0x07); b[1] = UInt8(len & 0xff)
        b[2] = UInt8(session >> 8); b[3] = UInt8(session & 0xff)
        b[10] = UInt8(packetId >> 8); b[11] = UInt8(packetId & 0xff)
        return b + body
    }

    struct Header {
        var flags: UInt8        // byte 0 with the 3 length bits masked off
        var length: Int         // low 11 bits of the first u16; must equal the datagram size
        var sessionId: UInt16   // bytes 2-3
        var ackedId: UInt16     // bytes 4-5 (meaningful for AckReply)
        var retransmitFrom: UInt16 // bytes 6-7 (meaningful for RetransmitRequest)
        var remoteId: UInt16    // bytes 10-11
        func has(_ f: UInt8) -> Bool { flags & f != 0 }
    }

    /// Returns nil for runts and for datagrams whose declared length differs from their size (upstream drops both).
    static func parse(_ b: [UInt8]) -> Header? {
        guard b.count >= headerSize else { return nil }
        let len = (Int(b[0] & 0x07) << 8) | Int(b[1])
        guard len == b.count else { return nil }
        return Header(flags: b[0] & 0xf8, length: len, sessionId: u16(b, 2), ackedId: u16(b, 4),
                      retransmitFrom: u16(b, 6), remoteId: u16(b, 10))
    }

    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { (UInt16(b[o]) << 8) | UInt16(b[o + 1]) }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }

    /// Next packet id after `id` (wraps at 32768, as upstream MAX_PACKET_ID).
    static func next(_ id: UInt16) -> UInt16 { UInt16((Int(id) + 1) % maxPacketId) }

    /// (to - from) in the 15-bit id space.
    static func distance(from: UInt16, to: UInt16) -> Int { (Int(to) - Int(from) + maxPacketId) % maxPacketId }

    /// Upstream _isPacketCoveredByAck: `packetId` is `ackId` or lies up to half the id space before it.
    static func covered(_ packetId: UInt16, byAck ackId: UInt16) -> Bool {
        distance(from: packetId, to: ackId) < maxPacketId / 2
    }
}

/// One command inside a packet body: u16 length (includes the 8-byte header), 2 unused bytes, 4-char name, payload.
struct ATEMCommand: Equatable {
    var name: String
    var payload: [UInt8]

    /// Splits a packet body (bytes after the 12-byte header). Malformed lengths stop parsing (upstream: break).
    /// Note: upstream loops `while remaining > 8`; we use `>= 8` so a header-only command (InCm) at the end
    /// of a packet is still seen. That only adds visibility of a payload-less command; it reads no offsets.
    static func split(_ body: [UInt8]) -> [ATEMCommand] {
        var out: [ATEMCommand] = []
        var pos = 0
        while body.count - pos >= 8 {
            let len = Int(ATEMPacket.u16(body, pos))
            if len < 8 || pos + len > body.count { break }
            let nameBytes = body[(pos + 4)..<(pos + 8)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            out.append(ATEMCommand(name: name, payload: Array(body[(pos + 8)..<(pos + len)])))
            pos += len
        }
        return out
    }

    /// Inverse of split for one command.
    var serialized: [UInt8] {
        let len = 8 + payload.count
        return [UInt8(len >> 8), UInt8(len & 0xff), 0, 0] + Array(name.utf8.prefix(4)) + payload
    }

    // MARK: Writes (upstream serialize(); every payload is 4 bytes, unused bytes zero)

    /// CPvI: u8 ME @0, u16 source @2.
    static func setPreview(me: Int = 0, source: Int) -> ATEMCommand { meSource("CPvI", me, source) }
    /// CPgI: u8 ME @0, u16 source @2.
    static func setProgram(me: Int = 0, source: Int) -> ATEMCommand { meSource("CPgI", me, source) }
    /// DCut: u8 ME @0.
    static func cut(me: Int = 0) -> ATEMCommand { ATEMCommand(name: "DCut", payload: [UInt8(me), 0, 0, 0]) }
    /// DAut: u8 ME @0.
    static func auto(me: Int = 0) -> ATEMCommand { ATEMCommand(name: "DAut", payload: [UInt8(me), 0, 0, 0]) }
    /// MAct: u16 macro index @0, u8 action @2 (MacroAction.Run = 0).
    static func runMacro(index: Int) -> ATEMCommand {
        ATEMCommand(name: "MAct", payload: [UInt8((index >> 8) & 0xff), UInt8(index & 0xff), 0, 0])
    }
    /// StrR: u8 streaming (1/0) @0.
    static func setStreaming(_ on: Bool) -> ATEMCommand { ATEMCommand(name: "StrR", payload: [on ? 1 : 0, 0, 0, 0]) }
    /// RcTM: u8 recording (1/0) @0. Upstream gates it on protocol >= 8.1.1; the Mini Pro ISO firmware is newer.
    static func setRecording(_ on: Bool) -> ATEMCommand { ATEMCommand(name: "RcTM", payload: [on ? 1 : 0, 0, 0, 0]) }

    private static func meSource(_ name: String, _ me: Int, _ source: Int) -> ATEMCommand {
        ATEMCommand(name: name, payload: [UInt8(me), 0, UInt8((source >> 8) & 0xff), UInt8(source & 0xff)])
    }
}

/// Decoded events. Only commands whose layout was confirmed against upstream are decoded.
enum ATEMEvent: Equatable {
    case program(me: Int, source: Int)                       // PrgI: u8 @0 = ME, u16 @2 = source
    case preview(me: Int, source: Int)                       // PrvI: u8 @0 = ME, u16 @2 = source
    case input(id: Int, longName: String, shortName: String) // InPr: u16 @0 id, 20B str @2, 4B str @22
    case product(String)                                     // _pin: 40B str @0 (model byte @40 ignored)
    case streamStatus(raw: UInt16)                           // StRS: u16 @0 status bits
    case recordStatus(raw: UInt16)                           // RTMS: u16 @0 status bits
    case streamDuration(seconds: Int)                        // SRST: u8 h,m,s,f,drop @0..4
    case recordDuration(seconds: Int)                        // RTMR: u8 h,m,s,f,drop @0..4
    case transition(me: Int, inTransition: Bool)             // TrPs: u8 ME @0, u8 inTransition @1 (== 1)
    case macro(index: Int, used: Bool, name: String)         // MPrp: u16 index @0, u8 used @2, u16 nameLen @4, name @8
    case macroRun(running: Bool, index: Int)                 // MRPr: u8 flags @0 (0x01 running), u16 index @2
    case initComplete                                        // InCm: no payload
    // TlIn (tally) is NOT parsed: layout not confirmed against upstream, and nothing in ATEMState needs it.

    static let streamingBit: UInt16 = 0x04
    static let recordingBit: UInt16 = 0x01

    static func decode(_ c: ATEMCommand) -> ATEMEvent? {
        let p = c.payload
        switch c.name {
        case "PrgI":
            guard p.count >= 4 else { return nil }
            return .program(me: Int(p[0]), source: Int(ATEMPacket.u16(p, 2)))
        case "PrvI":
            guard p.count >= 4 else { return nil }
            return .preview(me: Int(p[0]), source: Int(ATEMPacket.u16(p, 2)))
        case "InPr":
            guard p.count >= 26 else { return nil }
            return .input(id: Int(ATEMPacket.u16(p, 0)),
                          longName: cString(p, 2, 20), shortName: cString(p, 22, 4))
        case "_pin":
            guard p.count >= 40 else { return nil }
            return .product(cString(p, 0, 40))
        case "StRS":
            guard p.count >= 2 else { return nil }
            return .streamStatus(raw: ATEMPacket.u16(p, 0))
        case "RTMS":
            guard p.count >= 2 else { return nil }
            return .recordStatus(raw: ATEMPacket.u16(p, 0))
        case "SRST":
            guard p.count >= 3 else { return nil }
            return .streamDuration(seconds: Int(p[0]) * 3600 + Int(p[1]) * 60 + Int(p[2]))
        case "RTMR":
            guard p.count >= 3 else { return nil }
            return .recordDuration(seconds: Int(p[0]) * 3600 + Int(p[1]) * 60 + Int(p[2]))
        case "TrPs":
            guard p.count >= 2 else { return nil }
            return .transition(me: Int(p[0]), inTransition: p[1] == 1)
        case "MPrp":
            guard p.count >= 8 else { return nil }
            let nameLen = Int(ATEMPacket.u16(p, 4))
            return .macro(index: Int(ATEMPacket.u16(p, 0)), used: p[2] != 0, name: cString(p, 8, nameLen))
        case "MRPr":
            guard p.count >= 4 else { return nil }
            return .macroRun(running: p[0] & 0x01 != 0, index: Int(ATEMPacket.u16(p, 2)))
        case "InCm":
            return .initComplete
        default:
            return nil
        }
    }

    /// StreamingStatus word, decoded as upstream does: Idle 1, Connecting 2, Streaming 4, Stopping 32, first
    /// match wins except Streaming, which a later match (Stopping) may override.
    static func streamWord(_ raw: UInt16) -> String {
        var word = "idle"
        for (bit, w) in [(UInt16(1), "idle"), (2, "connecting"), (4, "streaming"), (32, "stopping")] where raw & bit == bit {
            word = w
            if bit != 4 { break }
        }
        return word
    }

    /// RecordingStatus word: Recording 1, Stopping 128, first match wins; otherwise idle.
    static func recordWord(_ raw: UInt16) -> String {
        if raw & 1 == 1 { return "recording" }
        if raw & 128 == 128 { return "stopping" }
        return "idle"
    }

    /// Null-terminated string inside a fixed-width field.
    private static func cString(_ p: [UInt8], _ offset: Int, _ len: Int) -> String {
        guard offset < p.count else { return "" }
        let slice = p[offset..<min(offset + len, p.count)]
        let end = slice.firstIndex(of: 0) ?? slice.endIndex
        return String(decoding: slice[slice.startIndex..<end], as: UTF8.self)
    }
}
