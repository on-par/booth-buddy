// Observe-only CoreMIDI input from ONE named source. It hands channel-voice bytes to a callback and nothing else:
// no thru, no forwarding, no cue firing. UNVERIFIED on hardware.
import Foundation
import CoreMIDI
import BoothSupport

final class CoreMIDIMonitor: @unchecked Sendable {
    private let sourceName: String
    private let onMessage: ([UInt8]) -> Void
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connected: MIDIEndpointRef = 0
    private let lock = SimpleLock()
    private let log = Log("LightingMIDI")

    init(sourceName: String, onMessage: @escaping ([UInt8]) -> Void) {
        self.sourceName = sourceName; self.onMessage = onMessage
    }

    func start() {
        var st = MIDIClientCreateWithBlock("Booth Brain MIDI monitor" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged { self?.connect() }
        }
        if st == noErr {
            st = MIDIInputPortCreateWithProtocol(client, "Lighting monitor" as CFString, ._1_0, &port) { [weak self] list, _ in
                self?.receive(list)
            }
        }
        if st != noErr { log.warn("coremidi monitor setup failed status=\(st)"); return }
        connect()
    }

    func stop() {
        if client != 0 { MIDIClientDispose(client); client = 0; port = 0 }
        lock.lock(); connected = 0; lock.unlock()
    }

    private func connect() {
        lock.lock(); let already = connected != 0; lock.unlock()
        guard !already, port != 0 else { return }
        guard let src = CoreMIDIEndpoints.source(named: sourceName) else {
            log.warn("midi monitor source missing name_len=\(sourceName.count)")
            return
        }
        let st = MIDIPortConnectSource(port, src, nil)
        if st != noErr { log.warn("midi monitor connect failed status=\(st)"); return }
        lock.lock(); connected = src; lock.unlock()
        log.info("midi monitor connected")
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        for pkt in list.unsafeSequence() {
            let count = min(Int(pkt.pointee.wordCount), 64)
            let words = withUnsafeBytes(of: pkt.pointee.words) { Array($0.bindMemory(to: UInt32.self).prefix(count)) }
            // Only MIDI 1.0 channel voice (message type 2); everything else is ignored.
            for w in words where w >> 28 == 0x2 {
                onMessage([UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0x7F), UInt8(w & 0x7F)])
            }
        }
    }
}
