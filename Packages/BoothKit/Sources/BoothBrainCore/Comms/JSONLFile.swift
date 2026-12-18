// Small append-only JSON-lines helper shared by ChatStore and FlightRecorder. Not thread-safe by itself:
// callers serialize access with their own lock.
import Foundation

struct JSONLFile {
    let directory: URL
    let prefix: String
    private let log: Log
    private var warned = false

    init(directory: URL, prefix: String, category: String) {
        self.directory = directory
        self.prefix = prefix
        self.log = Log(category)
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    func url(forDay day: String) -> URL { directory.appendingPathComponent("\(prefix)-\(day).jsonl") }

    /// Reads and decodes every line of the day's file. Bad lines are skipped with one warn.
    func load<T: Decodable>(_ type: T.Type, day: String) -> [T] {
        let url = url(forDay: day)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            log.warn("\(prefix) load failed error=\(errorCode(error))")
            return []
        }
        var out: [T] = []
        var bad = 0
        let decoder = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            if let v = try? decoder.decode(T.self, from: Data(line)) { out.append(v) } else { bad += 1 }
        }
        if bad > 0 { log.warn("\(prefix) skipped unreadable lines count=\(bad)") }
        return out
    }

    /// Appends one JSON line. On failure logs a single warn for the lifetime of this value and returns.
    mutating func append<T: Encodable>(_ value: T, day: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            var line = try enc.encode(value)
            line.append(UInt8(ascii: "\n"))
            let url = url(forDay: day)
            if !FileManager.default.fileExists(atPath: url.path) {
                try line.write(to: url, options: .atomic)
            } else {
                let h = try FileHandle(forWritingTo: url)
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: line)
            }
        } catch {
            if !warned {
                warned = true
                log.warn("\(prefix) write failed error=\(errorCode(error)); keeping in memory only")
            }
        }
    }
}
