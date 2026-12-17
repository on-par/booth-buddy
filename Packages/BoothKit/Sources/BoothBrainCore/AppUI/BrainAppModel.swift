// View model for the Brain status window. Polls BrainRuntime once a second on the main thread.
import Foundation
import Observation
import Darwin

public struct BrainAlertLine: Identifiable, Equatable {
    public let id = UUID()
    public let time: Date
    public let level: LogLevel
    public let category: String
    public let text: String
}

@Observable
public final class BrainAppModel {
    public let runtime: BrainRuntime

    public private(set) var config = BrainConfig()
    public private(set) var snapshot = BoothSnapshot()
    public private(set) var clientCount = 0
    public private(set) var talkback = PTTState()
    public private(set) var flight: [FlightEntry] = []
    public private(set) var pairingCode = "000000"
    public private(set) var simMode = true
    public private(set) var isRunning = false
    public private(set) var lanAddress: String?
    public private(set) var alerts: [BrainAlertLine] = []

    private var timer: Timer?
    private static let maxAlerts = 20

    public init(runtime: BrainRuntime = .shared) {
        self.runtime = runtime
        lanAddress = Self.firstLANAddress()
        installLogSink()
        refresh()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit { timer?.invalidate() }

    /// True only while the talkback strip is open (the one case that shows red ON AIR).
    public var onAir: Bool { talkback.state == .open }

    public func refresh() {
        isRunning = runtime.isRunning
        config = runtime.config
        pairingCode = runtime.pairingCode
        simMode = runtime.simMode
        if let hub = runtime.hub {
            snapshot = hub.snapshot()
            clientCount = hub.clientCount
        }
        if let s = runtime.services {
            talkback = s.talkback.currentState
            flight = Array(s.flight.today().suffix(10).reversed())
        }
    }

    private func installLogSink() {
        Log.sink = { [weak self] level, category, text in
            guard level >= .warn else { return }
            let line = BrainAlertLine(time: Date(), level: level, category: category, text: text)
            DispatchQueue.main.async {
                guard let self else { return }
                self.alerts.insert(line, at: 0)
                if self.alerts.count > Self.maxAlerts { self.alerts.removeLast(self.alerts.count - Self.maxAlerts) }
            }
        }
    }

    /// First non-loopback IPv4 address. Display only.
    static func firstLANAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else {
            Log("BrainAppModel").warn("getifaddrs failed errno=\(errno)")
            return nil
        }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cursor {
            defer { cursor = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            if rc == 0 { return String(cString: host) }
        }
        return nil
    }
}
