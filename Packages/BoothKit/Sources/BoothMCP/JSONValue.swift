// A JSON value for JSON-RPC messages, whose shape is only known at run time.
import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        // JSON has no infinity: a closed fader would fail to encode.
        case .double(let v): if v.isFinite { try c.encode(v) } else { try c.encode(v < 0 ? "-inf" : "inf") }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(_ key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    public var string: String? { if case .string(let s) = self { return s }; return nil }

    /// `nil` becomes null: the reader sees "not known", not a missing key.
    static func from(_ s: String?) -> JSONValue { s.map { .string($0) } ?? .null }
    static func from(_ n: Int?) -> JSONValue { n.map { .int($0) } ?? .null }
    static func from(_ b: Bool?) -> JSONValue { b.map { .bool($0) } ?? .null }
    /// One decimal is finer than any console control shown here.
    static func from(_ d: Double?) -> JSONValue { d.map { .double(($0 * 10).rounded() / 10) } ?? .null }

    var data: Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Cannot fail: every case above encodes, and non-finite numbers are strings.
        return (try? e.encode(self)) ?? Data("null".utf8)
    }
}
