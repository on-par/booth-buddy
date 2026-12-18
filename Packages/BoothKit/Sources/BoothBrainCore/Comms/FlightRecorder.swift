// Append-only flight log: flight-YYYY-MM-DD.jsonl plus an in-memory copy of today's entries.
import Foundation

public final class FlightRecorder: FlightService, @unchecked Sendable {
    private let lock = NSLock()
    private var file: JSONLFile
    private var day: String
    private var entries: [FlightEntry] = []

    public init(directory: URL) {
        file = JSONLFile(directory: directory, prefix: "flight", category: "FlightRecorder")
        day = JSONLFile.dayKey()
        entries = file.load(FlightEntry.self, day: day)
    }

    public func append(_ draft: FlightDraft) -> FlightEntry {
        let entry = FlightEntry(id: UUID().uuidString, ts: nowMs(), kind: draft.kind, source: draft.source,
                                text: draft.text, author: draft.author)
        lock.lock(); defer { lock.unlock() }
        rollIfNeeded()
        entries.append(entry)
        file.append(entry, day: day)
        return entry
    }

    public func today() -> [FlightEntry] {
        lock.lock(); defer { lock.unlock() }
        rollIfNeeded()
        return entries
    }

    public func exportCSV() -> String {
        let all = today()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        var out = "time,kind,source,author,text\r\n"
        for e in all {
            let time = f.string(from: Date(timeIntervalSince1970: Double(e.ts) / 1000))
            let cols = [time, e.kind.rawValue, e.source.rawValue, e.author ?? "", e.text]
            out += cols.map(Self.csvField).joined(separator: ",") + "\r\n"
        }
        return out
    }

    private func rollIfNeeded() {
        let now = JSONLFile.dayKey()
        if now != day { day = now; entries.removeAll() }
    }

    private static func csvField(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
