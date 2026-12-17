// OSC 1.0 message encode/decode for i, f, s, b with 4-byte padding. Shared so any On PAR app can speak OSC.
import Foundation

public enum OSCArgument: Equatable, Sendable {
    case int(Int32)
    case float(Float)
    case string(String)
    case blob(Data)

    public var tag: Character {
        switch self { case .int: return "i"; case .float: return "f"; case .string: return "s"; case .blob: return "b" }
    }

    /// Numeric view: ints and floats as Double, nil otherwise.
    public var doubleValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .float(let v): return Double(v)
        default: return nil
        }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
}

public struct OSCMessage: Equatable, Sendable {
    public var address: String
    public var arguments: [OSCArgument]

    public init(_ address: String, _ arguments: [OSCArgument] = []) {
        self.address = address; self.arguments = arguments
    }

    public func encoded() -> Data {
        var d = Data()
        OSCMessage.appendString(address, to: &d)
        OSCMessage.appendString("," + String(arguments.map(\.tag)), to: &d)
        for a in arguments {
            switch a {
            case .int(let v): withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) }
            case .float(let v): withUnsafeBytes(of: v.bitPattern.bigEndian) { d.append(contentsOf: $0) }
            case .string(let s): OSCMessage.appendString(s, to: &d)
            case .blob(let b):
                withUnsafeBytes(of: Int32(b.count).bigEndian) { d.append(contentsOf: $0) }
                d.append(b)
                let pad = (4 - b.count % 4) % 4
                if pad > 0 { d.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            }
        }
        return d
    }

    /// Decodes a single OSC message (bundles are not used by the X32). Returns nil on malformed input.
    public static func decode(_ data: Data) -> OSCMessage? {
        let bytes = [UInt8](data)
        var i = 0
        guard let address = readString(bytes, &i), address.hasPrefix("/") else { return nil }
        if i >= bytes.count { return OSCMessage(address, []) }
        guard let tags = readString(bytes, &i), tags.hasPrefix(",") else { return OSCMessage(address, []) }
        var args: [OSCArgument] = []
        for t in tags.dropFirst() {
            switch t {
            case "i":
                guard let v = readUInt32(bytes, &i) else { return nil }
                args.append(.int(Int32(bitPattern: v)))
            case "f":
                guard let v = readUInt32(bytes, &i) else { return nil }
                args.append(.float(Float(bitPattern: v)))
            case "s":
                guard let s = readString(bytes, &i) else { return nil }
                args.append(.string(s))
            case "b":
                guard let n = readUInt32(bytes, &i) else { return nil }
                let len = Int(Int32(bitPattern: n))
                guard len >= 0, i + len <= bytes.count else { return nil }
                args.append(.blob(Data(bytes[i..<(i + len)])))
                i += len + (4 - len % 4) % 4
            default:
                return nil
            }
        }
        return OSCMessage(address, args)
    }

    static func appendString(_ s: String, to d: inout Data) {
        let u = Array(s.utf8)
        d.append(contentsOf: u)
        let pad = 4 - (u.count % 4)
        d.append(contentsOf: [UInt8](repeating: 0, count: pad))
    }

    static func readString(_ b: [UInt8], _ i: inout Int) -> String? {
        guard i < b.count, let end = b[i...].firstIndex(of: 0) else { return nil }
        let s = String(decoding: b[i..<end], as: UTF8.self)
        let len = end - i
        i += len + (4 - len % 4)
        return s
    }

    static func readUInt32(_ b: [UInt8], _ i: inout Int) -> UInt32? {
        guard i + 4 <= b.count else { return nil }
        let v = UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
        i += 4
        return v
    }
}
