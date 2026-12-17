// LANE I owns the body. Frozen surface: init(directory:), FlightService. STUB.
import Foundation

public final class FlightRecorder: FlightService, @unchecked Sendable {
    public init(directory: URL) {}
    public func append(_ draft: FlightDraft) -> FlightEntry {
        FlightEntry(id: UUID().uuidString, ts: nowMs(), kind: draft.kind, source: draft.source, text: draft.text, author: draft.author)
    }
    public func today() -> [FlightEntry] { [] }
    public func exportCSV() -> String { "time,kind,source,author,text\n" }
}
