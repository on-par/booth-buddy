// LANE E. ATEM UDP packet framing and read-only command parsers.
//
// Ported from the public MIT-licensed Sofie atem-connection project
// (github.com/Sofie-Automation/sofie-atem-connection); see THIRD_PARTY_NOTICES.md.
// Layouts below were cross-checked against upstream source (atemSocketChild.ts, atemSocket.ts and the
// individual command files). Anything not cross-checked is marked UNVERIFIED.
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

    struct Header {
        var flags: UInt8        // byte 0 with the 3 length bits masked off
        var length: Int         // low 11 bits of the first u16; must equal the datagram size
        var sessionId: UInt16   // bytes 2-3
        var ackedId: UInt16     // bytes 4-5 (meaningful for AckReply)
        var remoteId: UInt16    // bytes 10-11
        func has(_ f: UInt8) -> Bool { flags & f != 0 }
    }

    /// Returns nil for runts and for datagrams whose declared length differs from their size (upstream drops both).
    static func parse(_ b: [UInt8]) -> Header? {
        guard b.count >= headerSize else { return nil }
        let len = (Int(b[0] & 0x07) << 8) | Int(b[1])
        guard len == b.count else { return nil }
        return Header(flags: b[0] & 0xf8, length: len, sessionId: u16(b, 2), ackedId: u16(b, 4), remoteId: u16(b, 10))
    }

    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { (UInt16(b[o]) << 8) | UInt16(b[o + 1]) }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }

    /// Next packet id after `id` (wraps at 32768, as upstream MAX_PACKET_ID).
    static func next(_ id: UInt16) -> UInt16 { UInt16((Int(id) + 1) % maxPacketId) }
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
}

/// Decoded read-only events. Only commands whose layout was confirmed against upstream are decoded.
enum ATEMEvent: Equatable {
    case program(me: Int, source: Int)                       // PrgI: u8 @0 = ME, u16 @2 = source
    case preview(me: Int, source: Int)                       // PrvI: u8 @0 = ME, u16 @2 = source
    case input(id: Int, longName: String, shortName: String) // InPr: u16 @0 id, 20B str @2, 4B str @22
    case product(String)                                     // _pin: 40B str @0 (model byte @40 ignored)
    case streamStatus(raw: UInt16)                           // StRS: u16 @0 (bit 0x04 = Streaming per upstream enum)
    case recordStatus(raw: UInt16)                           // RTMS: u16 @0 (bit 0x01 = Recording per upstream enum)
    case streamDuration(seconds: Int)                        // SRST: u8 h,m,s,f,drop @0..4
    case recordDuration(seconds: Int)                        // RTMR: u8 h,m,s,f,drop @0..4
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
        case "InCm":
            return .initComplete
        default:
            return nil
        }
    }

    /// Null-terminated string inside a fixed-width field.
    private static func cString(_ p: [UInt8], _ offset: Int, _ len: Int) -> String {
        let slice = p[offset..<min(offset + len, p.count)]
        let end = slice.firstIndex(of: 0) ?? slice.endIndex
        return String(decoding: slice[slice.startIndex..<end], as: UTF8.self)
    }
}
