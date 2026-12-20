// Envelope {"v":1,"t":"<type>","id":"<optional>","p":{...}} and the JSON codec. v stays 1; later fields are additive.
import Foundation

public let boothProtocolVersion = 1

public enum CodecError: Error, Equatable {
    case badEnvelope
    case badPayload(type: String)
}

private struct Head: Decodable {
    var v: Int?
    var t: String
    var id: String?
}

private struct Body<P: Decodable>: Decodable {
    var p: P
}

private struct Out<P: Encodable>: Encodable {
    var v: Int
    var t: String
    var id: String?
    var p: P
}

public enum MessageCodec {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private static func enc<P: Encodable>(_ t: String, _ id: String?, _ p: P) -> Data {
        do {
            return try encoder.encode(Out(v: boothProtocolVersion, t: t, id: id, p: p))
        } catch {
            // Encoding plain value types cannot fail in practice; fall back to an envelope with an empty payload.
            NSLog("[BoothProtocol] warn encode-failed t=%@ error=%@", t, String(describing: type(of: error)))
            return (try? encoder.encode(Out(v: boothProtocolVersion, t: t, id: id, p: Empty()))) ?? Data()
        }
    }

    private static func dec<P: Decodable>(_ type: P.Type, _ data: Data, _ t: String) throws -> P {
        do {
            return try JSONDecoder().decode(Body<P>.self, from: data).p
        } catch {
            throw CodecError.badPayload(type: t)
        }
    }

    // MARK: Client

    public static func encode(_ message: ClientMessage, id: String? = nil) -> Data {
        let t = message.type
        switch message {
        case .hello(let p): return enc(t, id, p)
        case .ping(let p): return enc(t, id, p)
        case .mixerSetMute(let p): return enc(t, id, p)
        case .mixerSetFader(let p): return enc(t, id, p)
        case .ppTrigger(let p): return enc(t, id, p)
        case .ppStageMessage(let p): return enc(t, id, p)
        case .pcoAdvance(let p): return enc(t, id, p)
        case .lightingTrigger(let p): return enc(t, id, p)
        case .listenStart(let p): return enc(t, id, p)
        case .pttBegin(let p): return enc(t, id, p)
        case .pttHeartbeat(let p): return enc(t, id, p)
        case .pttEnd(let p): return enc(t, id, p)
        case .chatSend(let p): return enc(t, id, p)
        case .chatHistory(let p): return enc(t, id, p)
        case .flightLog(let p): return enc(t, id, p)
        case .flightExport(let p): return enc(t, id, p)
        case .mixerSetStrip(let p): return enc(t, id, p)
        case .mixerSubscribe(let p): return enc(t, id, p)
        case .ppTriggerIndex(let p): return enc(t, id, p)
        case .ppTimer(let p): return enc(t, id, p)
        case .atemSetPreview(let p): return enc(t, id, p)
        case .atemSetProgram(let p): return enc(t, id, p)
        case .atemCut(let p), .atemAuto(let p): return enc(t, id, p)
        case .atemMacro(let p): return enc(t, id, p)
        case .atemStream(let p): return enc(t, id, p)
        case .atemRecord(let p): return enc(t, id, p)
        case .pcoControl(let p): return enc(t, id, p)
        case .mixerSetSolo(let p): return enc(t, id, p)
        case .mixerRename(let p): return enc(t, id, p)
        case .mixerSetLiveStrips(let p): return enc(t, id, p)
        case .lightingSetPinned(let p): return enc(t, id, p)
        case .mixerArmMain(let p): return enc(t, id, p)
        case .mixerInspect(let p): return enc(t, id, p)
        case .mixerSetProcessing(let p): return enc(t, id, p)
        case .ppClearStageMessage, .pcoTakeControl, .lightingNext, .listenStop, .flightList, .unknown,
             .lightingPrevious, .pttKill, .mixerClearSolo, .mixerRefreshNames:
            return enc(t, id, Empty())
        }
    }

    public static func decodeClient(_ data: Data) throws -> ClientEnvelope {
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else { throw CodecError.badEnvelope }
        let t = head.t
        let m: ClientMessage
        switch t {
        case "hello": m = .hello(try dec(Hello.self, data, t))
        case "ping": m = .ping(try dec(Ping.self, data, t))
        case "mixer.setMute": m = .mixerSetMute(try dec(SetMute.self, data, t))
        case "mixer.setFader": m = .mixerSetFader(try dec(SetFader.self, data, t))
        case "pp.trigger": m = .ppTrigger(try dec(PPTrigger.self, data, t))
        case "pp.stageMessage": m = .ppStageMessage(try dec(StageMessage.self, data, t))
        case "pp.clearStageMessage": m = .ppClearStageMessage
        case "pco.advance": m = .pcoAdvance(try dec(PCOAdvance.self, data, t))
        case "pco.takeControl": m = .pcoTakeControl
        case "lighting.trigger": m = .lightingTrigger(try dec(LightingTrigger.self, data, t))
        case "lighting.next": m = .lightingNext
        case "listen.start": m = .listenStart(try dec(ListenStart.self, data, t))
        case "listen.stop": m = .listenStop
        case "ptt.begin": m = .pttBegin(try dec(PTTBegin.self, data, t))
        case "ptt.hb": m = .pttHeartbeat(try dec(PTTHeartbeat.self, data, t))
        case "ptt.end": m = .pttEnd(try dec(PTTEnd.self, data, t))
        case "chat.send": m = .chatSend(try dec(ChatSend.self, data, t))
        case "chat.history": m = .chatHistory(try dec(ChatHistoryRequest.self, data, t))
        case "flight.log": m = .flightLog(try dec(FlightLog.self, data, t))
        case "flight.list": m = .flightList
        case "flight.export": m = .flightExport(try dec(FlightExport.self, data, t))
        case "mixer.setStrip": m = .mixerSetStrip(try dec(SetStrip.self, data, t))
        case "mixer.subscribe": m = .mixerSubscribe(try dec(MixerSubscribe.self, data, t))
        case "pp.triggerIndex": m = .ppTriggerIndex(try dec(PPTriggerIndex.self, data, t))
        case "pp.timer": m = .ppTimer(try dec(PPTimer.self, data, t))
        case "atem.setPreview": m = .atemSetPreview(try dec(ATEMSetPreview.self, data, t))
        case "atem.setProgram": m = .atemSetProgram(try dec(ATEMSetProgram.self, data, t))
        case "atem.cut": m = .atemCut(try dec(ATEMTransition.self, data, t))
        case "atem.auto": m = .atemAuto(try dec(ATEMTransition.self, data, t))
        case "atem.macro": m = .atemMacro(try dec(ATEMMacro.self, data, t))
        case "atem.stream": m = .atemStream(try dec(ATEMStream.self, data, t))
        case "atem.record": m = .atemRecord(try dec(ATEMRecord.self, data, t))
        case "lighting.previous": m = .lightingPrevious
        case "pco.control": m = .pcoControl(try dec(PCOControl.self, data, t))
        case "ptt.kill": m = .pttKill
        case "mixer.setSolo": m = .mixerSetSolo(try dec(MixerSetSolo.self, data, t))
        case "mixer.clearSolo": m = .mixerClearSolo
        case "mixer.refreshNames": m = .mixerRefreshNames
        case "mixer.rename": m = .mixerRename(try dec(MixerRename.self, data, t))
        case "mixer.setLiveStrips": m = .mixerSetLiveStrips(try dec(MixerLiveStrips.self, data, t))
        case "lighting.setPinned": m = .lightingSetPinned(try dec(LightingSetPinned.self, data, t))
        case "mixer.armMain": m = .mixerArmMain(try dec(MixerArmMain.self, data, t))
        case "mixer.inspect": m = .mixerInspect(try dec(MixerInspect.self, data, t))
        case "mixer.setProcessing": m = .mixerSetProcessing(try dec(MixerSetProcessing.self, data, t))
        default: m = .unknown(t)
        }
        return ClientEnvelope(id: head.id, message: m)
    }

    // MARK: Server

    public static func encode(_ message: ServerMessage, id: String? = nil) -> Data {
        let t = message.type
        switch message {
        case .welcome(let p): return enc(t, id, p)
        case .helloRejected(let p): return enc(t, id, p)
        case .pong(let p): return enc(t, id, p)
        case .ack(let p): return enc(t, id, p)
        case .mixerState(let p): return enc(t, id, p)
        case .mixerMeters(let p): return enc(t, id, p)
        case .ppState(let p): return enc(t, id, p)
        case .pcoState(let p): return enc(t, id, p)
        case .teamState(let p): return enc(t, id, p)
        case .atemState(let p): return enc(t, id, p)
        case .lightingState(let p): return enc(t, id, p)
        case .links(let p): return enc(t, id, p)
        case .presence(let p): return enc(t, id, p)
        case .listenState(let p): return enc(t, id, p)
        case .pttState(let p): return enc(t, id, p)
        case .pttDenied(let p): return enc(t, id, p)
        case .chatMessage(let p): return enc(t, id, p)
        case .chatHistory(let p): return enc(t, id, p)
        case .flightEntry(let p): return enc(t, id, p)
        case .flightList(let p): return enc(t, id, p)
        case .flightExportData(let p): return enc(t, id, p)
        case .alert(let p): return enc(t, id, p)
        case .mixerStrips(let p): return enc(t, id, p)
        case .mixerLevels(let p): return enc(t, id, p)
        case .devicesState(let p): return enc(t, id, p)
        case .mixerProcessing(let p): return enc(t, id, p)
        case .ppThumbnail(let p): return enc(t, id, p)
        case .unknown: return enc(t, id, Empty())
        }
    }

    public static func decodeServer(_ data: Data) throws -> ServerMessage {
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else { throw CodecError.badEnvelope }
        let t = head.t
        switch t {
        case "welcome": return .welcome(try dec(Welcome.self, data, t))
        case "hello.rejected": return .helloRejected(try dec(HelloRejected.self, data, t))
        case "pong": return .pong(try dec(Pong.self, data, t))
        case "ack": return .ack(try dec(Ack.self, data, t))
        case "mixer.state": return .mixerState(try dec(MixerState.self, data, t))
        case "mixer.meters": return .mixerMeters(try dec(Meters.self, data, t))
        case "pp.state": return .ppState(try dec(PPState.self, data, t))
        case "pco.state": return .pcoState(try dec(PCOState.self, data, t))
        case "team.state": return .teamState(try dec(TeamState.self, data, t))
        case "atem.state": return .atemState(try dec(ATEMState.self, data, t))
        case "lighting.state": return .lightingState(try dec(LightingState.self, data, t))
        case "links": return .links(try dec(Links.self, data, t))
        case "presence": return .presence(try dec(Presence.self, data, t))
        case "listen.state": return .listenState(try dec(ListenState.self, data, t))
        case "ptt.state": return .pttState(try dec(PTTState.self, data, t))
        case "ptt.denied": return .pttDenied(try dec(PTTDenied.self, data, t))
        case "chat.message": return .chatMessage(try dec(ChatMessage.self, data, t))
        case "chat.history": return .chatHistory(try dec(ChatHistory.self, data, t))
        case "flight.entry": return .flightEntry(try dec(FlightEntry.self, data, t))
        case "flight.list": return .flightList(try dec(FlightList.self, data, t))
        case "flight.exportData": return .flightExportData(try dec(FlightExportData.self, data, t))
        case "alert": return .alert(try dec(Alert.self, data, t))
        case "mixer.strips": return .mixerStrips(try dec(MixerStrips.self, data, t))
        case "mixer.levels": return .mixerLevels(try dec(MixerLevels.self, data, t))
        case "devices.state": return .devicesState(try dec(DevicesState.self, data, t))
        case "mixer.processing": return .mixerProcessing(try dec(MixerProcessingList.self, data, t))
        case "pp.thumbnail": return .ppThumbnail(try dec(PPThumbnail.self, data, t))
        default: return .unknown(t)
        }
    }

    /// Encodes any value as JSON (used by debug routes and persistence).
    public static func json<T: Encodable>(_ value: T) -> Data {
        do { return try encoder.encode(value) } catch {
            NSLog("[BoothProtocol] warn json-encode-failed type=%@", String(describing: T.self))
            return Data("null".utf8)
        }
    }
}
