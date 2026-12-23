// The tools the MCP server offers. Every one is a read of state the Brain already holds, or a console read it already
// makes: no tool can reach CommandRouter, so none can change the booth. A control tool is a later, separate decision and
// must go through CommandRouter with its own role and permissions.
import Foundation
import BoothProtocol

/// What the tools need from the Brain.
public protocol BoothSource: Sendable {
    var brainName: String { get }
    var simulated: Bool { get }
    func snapshot() -> BoothSnapshot
    /// Asks the console for one strip's trim, low cut and EQ ("ch/3"); the answer arrives in snapshot().processing.
    func startReading(strip: String, reader: String)
    func stopReading(reader: String)
}

public struct BoothTools: Sendable {
    public enum Name: String, CaseIterable, Sendable {
        case status = "get_booth_status"
        case channels = "list_channels"
        case channel = "get_channel"
        case plan = "get_service_plan"
        case slide = "get_current_slide"
    }

    struct Failure: Error { let message: String }

    private static let kinds: [StripKind] = [.ch, .auxin, .bus, .dca, .main, .mutegroup]
    /// The console normally answers within a few hundred ms.
    private static let readTimeoutMs = 2500
    /// A strip read earlier is already in the snapshot; give its refresh this long to land.
    private static let refreshMs = 250
    private static let pollMs = 50

    private let source: BoothSource
    public init(source: BoothSource) { self.source = source }

    // MARK: Definitions

    static let list: [JSONValue] = [
        tool(.status, "Booth status", "Which booth devices (console, ProPresenter, Planning Center, switcher, lighting, audio) are connected, and whether the switcher is streaming or recording."),
        tool(.channels, "Console channels", "Name, mute and fader level in dB of the console's strips, as the console last reported them.",
             ["kind": .object(["type": .string("string"), "enum": .array(kinds.map { .string($0.rawValue) }),
                               "description": .string("Which strips. Default ch, the input channels.")])]),
        tool(.channel, "One console channel", "One input channel or aux input: name, mute, fader, digital trim, low cut and the four EQ bands, read from the console.",
             ["number": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(32), "description": .string("Channel number: 1 to 32, or 1 to 8 for auxin.")]),
              "kind": .object(["type": .string("string"), "enum": .array([.string("ch"), .string("auxin")]), "description": .string("Default ch.")])],
             required: ["number"]),
        tool(.plan, "Service plan", "Today's Planning Center service order, and which item is live."),
        tool(.slide, "Current slide", "The presentation, slide number and text on screen in ProPresenter, and the next slide."),
    ]

    private static func tool(_ name: Name, _ title: String, _ description: String, _ properties: [String: JSONValue] = [:],
                             required: [String] = []) -> JSONValue {
        .object(["name": .string(name.rawValue), "title": .string(title), "description": .string(description),
                 "inputSchema": .object(["type": .string("object"), "properties": .object(properties),
                                         "required": .array(required.map { .string($0) }), "additionalProperties": .bool(false)]),
                 "annotations": .object(["readOnlyHint": .bool(true), "openWorldHint": .bool(false)])])
    }

    // MARK: Calls

    func call(_ name: Name, _ args: [String: JSONValue]) async -> (text: String, failed: Bool) {
        do {
            let value: JSONValue
            switch name {
            case .status: value = status()
            case .channels: value = try channels(args)
            case .channel: value = try await channel(args)
            case .plan: value = plan()
            case .slide: value = slide()
            }
            return (String(decoding: value.data, as: UTF8.self), false)
        } catch {
            return ((error as? Failure)?.message ?? "Could not read that from Booth Buddy.", true)
        }
    }

    private func status() -> JSONValue {
        let s = source.snapshot()
        return .object([
            "brainName": .string(source.brainName), "simulated": .bool(source.simulated),
            "devices": .array((s.devices ?? []).map {
                .object(["id": .string($0.id), "mode": .string($0.mode.rawValue), "state": .string($0.state.rawValue), "detail": .from($0.detail)])
            }),
            "streaming": .bool(s.atem.streaming), "recording": .bool(s.atem.recording),
        ])
    }

    private func kind(_ args: [String: JSONValue], allowed: [StripKind]) throws -> StripKind {
        guard let raw = args["kind"] else { return .ch }
        guard let k = raw.string.flatMap(StripKind.init(rawValue:)), allowed.contains(k) else {
            throw Failure(message: "\"kind\" must be one of: \(allowed.map(\.rawValue).joined(separator: ", ")).")
        }
        return k
    }

    /// Throws when the Brain has never read the console. An offline console still answers with its last known state.
    private func strips(_ s: BoothSnapshot) throws -> (strips: [MixerStrip], console: String) {
        let device = s.devices?.first { $0.id == LinkID.mixer.rawValue }
        guard let strips = s.strips, !strips.isEmpty else {
            throw Failure(message: device?.mode == .off
                ? "The console is turned off in Booth Buddy. Turn it on in Settings, Mixer tab, on the booth Mac."
                : "Booth Buddy has not read the console yet. Check that the console is on and its address is right in Settings, Mixer tab, on the booth Mac.")
        }
        return (strips, device?.state.rawValue ?? DeviceHealth.offline.rawValue)
    }

    private func view(_ s: MixerStrip) -> [String: JSONValue] {
        ["kind": .string(s.kind.rawValue), "number": .int(s.index), "name": .string(s.name), "muted": .bool(s.muted),
         // A mute group has no fader.
         "faderDb": s.kind == .mutegroup ? .null : .from(X32Taper.db(s.fader))]
    }

    private func channels(_ args: [String: JSONValue]) throws -> JSONValue {
        let kind = try kind(args, allowed: Self.kinds)
        let (all, console) = try strips(source.snapshot())
        return .object(["console": .string(console), "channels": .array(all.filter { $0.kind == kind }.map { .object(view($0)) })])
    }

    private func channel(_ args: [String: JSONValue]) async throws -> JSONValue {
        let kind = try kind(args, allowed: [.ch, .auxin])
        let last = kind == .ch ? 32 : 8
        guard case .int(let number)? = args["number"], (1...last).contains(number) else {
            throw Failure(message: "\"number\" must be a whole number from 1 to \(last).")
        }
        let id = "\(kind.rawValue)/\(number)"
        _ = try strips(source.snapshot())

        let reader = "mcp-\(UUID().uuidString)"
        source.startReading(strip: id, reader: reader)
        defer { source.stopReading(reader: reader) }
        var waited = 0
        var p: MixerProcessing?
        repeat {
            try? await Task.sleep(nanoseconds: UInt64(Self.pollMs) * 1_000_000)
            waited += Self.pollMs
            p = source.snapshot().processing?.first { $0.id == id }
        } while waited < Self.readTimeoutMs && (waited < Self.refreshMs || !Self.isComplete(p, kind))

        let (all, console) = try strips(source.snapshot())
        guard let strip = all.first(where: { $0.id == id }) else { throw Failure(message: "The console did not report \(id).") }
        var out = view(strip)
        out["console"] = .string(console)
        // null = not read from the console.
        out["trimDb"] = .from(p?.trim)
        out["lowCutOn"] = .from(p?.hpfOn)
        out["lowCutHz"] = .from(p?.hpfFreq)
        out["eqOn"] = .from(p?.eqOn)
        out["eqBands"] = p?.bands.map { .array($0.map { b in
            .object(["type": .string(b.type.short), "hz": .from(b.freq), "gainDb": b.type.usesGain ? .from(b.gain) : .null,
                     "q": b.type.usesQ ? .from(b.q) : .null])
        }) } ?? .null
        return .object(out)
    }

    static func isComplete(_ p: MixerProcessing?, _ kind: StripKind) -> Bool {
        guard let p, p.trim != nil, p.eqOn != nil, p.bands?.count == 4 else { return false }
        return kind != .ch || (p.hpfOn != nil && p.hpfFreq != nil) // aux inputs have no low cut
    }

    private func plan() -> JSONValue {
        let p = source.snapshot().pco
        return .object([
            "service": .string(p.serviceLabel),
            "items": .array(p.items.map {
                .object(["title": .string($0.title), "kind": .string($0.kind.rawValue), "lengthSec": .int($0.lengthSec),
                         "detail": .from($0.detail), "status": .string($0.status.rawValue), "live": .bool($0.id == p.currentItemId)])
            }),
        ])
    }

    private func slide() -> JSONValue {
        let p = source.snapshot().pp
        return .object(["presentation": .from(p.presentationName), "slideNumber": .from(p.slideIndex.map { $0 + 1 }),
                        "slideCount": .from(p.slideCount), "text": .from(p.current?.text), "nextText": .from(p.next?.text)])
    }
}
