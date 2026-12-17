// Shared logging. Rule: every catch or fallback logs one warn/debug line with an identifier and a status or
// error code. Never log message bodies, tokens or secrets.
import Foundation
import os

public enum LogLevel: Int, Comparable, Sendable {
    case debug = 0, info, warn, error
    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
    var tag: String { ["debug", "info", "warn", "error"][rawValue] }
}

public struct Log: Sendable {
    public let category: String
    private let logger: Logger

    /// Minimum level echoed to stderr (CLI runs). os_log always receives everything.
    nonisolated(unsafe) public static var stderrLevel: LogLevel = .info
    /// Optional extra sink (Brain app shows recent lines). Called on the logging thread.
    nonisolated(unsafe) public static var sink: (@Sendable (LogLevel, String, String) -> Void)?

    public init(_ category: String) {
        self.category = category
        self.logger = Logger(subsystem: "com.onpar.booth", category: category)
    }

    public func debug(_ msg: @autoclosure () -> String) { emit(.debug, msg()) }
    public func info(_ msg: @autoclosure () -> String) { emit(.info, msg()) }
    public func warn(_ msg: @autoclosure () -> String) { emit(.warn, msg()) }
    public func error(_ msg: @autoclosure () -> String) { emit(.error, msg()) }

    private func emit(_ level: LogLevel, _ text: String) {
        switch level {
        case .debug: logger.debug("\(text, privacy: .public)")
        case .info: logger.info("\(text, privacy: .public)")
        case .warn: logger.warning("\(text, privacy: .public)")
        case .error: logger.error("\(text, privacy: .public)")
        }
        if level >= Log.stderrLevel {
            let line = "\(Log.timestamp()) [\(level.tag)] \(category): \(text)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        Log.sink?(level, category, text)
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }
}

/// Short code for an Error suitable for logs (type and NSError code, never a body).
public func errorCode(_ error: Error) -> String {
    let ns = error as NSError
    return "\(type(of: error)):\(ns.domain):\(ns.code)"
}
