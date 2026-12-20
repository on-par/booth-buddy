// In-process ProPresenter simulator: a 12-slide "Amazing Grace" deck and three timers on 127.0.0.1.
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import AppKit

public final class SimProPresenterServer: @unchecked Sendable {
    private let server: MiniHTTPServer
    private let lock = SimpleLock()
    private var index = 3
    private var stage = "Repeat chorus ×2"
    private var timers: [SimTimer] = [
        SimTimer(uuid: "SIM-TIMER-COUNTDOWN", name: "Service Countdown", duration: 300, allowsOverrun: false),
        SimTimer(uuid: "SIM-TIMER-SERMON", name: "Sermon", duration: 1800, allowsOverrun: true),
        SimTimer(uuid: "SIM-TIMER-ELAPSED", name: "Elapsed", duration: nil, allowsOverrun: false),
    ]

    private static let presentationUUID = "SIM-PRES-AMAZING-GRACE"
    private static let name = "Amazing Grace"
    /// (group, label, text). Index runs across groups, as in ProPresenter.
    private static let deck: [(group: String, label: String, text: String)] = [
        ("Verse 1", "Intro", "Amazing grace! How sweet the sound,\nThat saved a wretch like me!"),
        ("Verse 1", "", "'Twas grace that taught\nmy heart to fear,"),
        ("Verse 1", "", "And grace my fears relieved;\nHow precious did that grace appear"),
        ("Verse 2", "", "I once was lost,\nbut now am found"),
        ("Verse 2", "", "Was blind,\nbut now I see"),
        ("Verse 2", "Tag", "The hour I first believed!"),
        ("Verse 3", "", "Through many dangers, toils and snares,\nI have already come;"),
        ("Verse 3", "", "'Tis grace hath brought me safe thus far,\nAnd grace will lead me home."),
        ("Verse 4", "", "The Lord has promised good to me,\nHis word my hope secures;"),
        ("Verse 4", "", "He will my shield and portion be,\nAs long as life endures."),
        ("Verse 5", "", "When we've been there ten thousand years,\nBright shining as the sun,"),
        ("Verse 5", "Ending", "We've no less days to sing God's praise\nThan when we'd first begun."),
    ]

    public init(port: UInt16) {
        server = MiniHTTPServer(port: port, loopbackOnly: true)
        registerRoutes()
    }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }

    private static func slideJSON(_ i: Int) -> Any {
        guard i >= 0 && i < deck.count else { return NSNull() }
        return ["text": deck[i].text, "notes": "", "uuid": "sim-slide-\(i + 1)"] as [String: Any]
    }

    private static func json(_ o: Any) -> HTTPResponse {
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
        return .json(d)
    }

    private static var presentationJSON: [String: Any] {
        var groups: [[String: Any]] = []
        for s in deck {
            let slide: [String: Any] = ["enabled": true, "notes": "", "text": s.text, "label": s.label]
            if groups.last?["name"] as? String == s.group {
                groups[groups.count - 1]["slides"] = (groups[groups.count - 1]["slides"] as? [Any] ?? []) + [slide]
            } else {
                groups.append(["name": s.group, "color": NSNull(), "slides": [slide]])
            }
        }
        return ["id": ["uuid": presentationUUID, "name": name, "index": 0], "groups": groups]
    }

    private func registerRoutes() {
        server.route("GET", "/v1/status/slide") { [self] _ in
            lock.lock(); let i = index; lock.unlock()
            return Self.json(["current": Self.slideJSON(i), "next": Self.slideJSON(i + 1)])
        }
        server.route("GET", "/v1/presentation/slide_index") { [self] _ in
            lock.lock(); let i = index; lock.unlock()
            return Self.json(["presentation_index": ["index": i, "presentation_id":
                ["uuid": Self.presentationUUID, "name": Self.name, "index": 0]]])
        }
        server.route("GET", "/v1/presentation/active") { _ in
            Self.json(["presentation": Self.presentationJSON])
        }
        for i in Self.deck.indices {
            server.route("GET", "/v1/presentation/\(Self.presentationUUID)/thumbnail/\(i)") { _ in
                guard let d = SimSlideRenderer.jpeg(text: Self.deck[i].text) else { return .notFound }
                return HTTPResponse(status: 200, contentType: "image/jpeg", body: d)
            }
            server.route("GET", "/v1/presentation/active/\(i)/trigger") { [self] _ in
                lock.lock(); index = i; lock.unlock()
                return HTTPResponse(status: 204)
            }
        }
        server.route("GET", "/v1/trigger/next") { [self] _ in
            lock.lock(); index = min(Self.deck.count - 1, index + 1); lock.unlock()
            return .text("")
        }
        server.route("GET", "/v1/trigger/previous") { [self] _ in
            lock.lock(); index = max(0, index - 1); lock.unlock()
            return .text("")
        }
        server.route("GET", "/v1/stage/message") { [self] _ in
            lock.lock(); let s = stage; lock.unlock()
            return Self.json(s)
        }
        server.route("PUT", "/v1/stage/message") { [self] req in
            let parsed = try? JSONSerialization.jsonObject(with: req.body, options: [.fragmentsAllowed])
            let s = (parsed as? String) ?? String(decoding: req.body, as: UTF8.self)
            lock.lock(); stage = s; lock.unlock()
            return HTTPResponse(status: 204)
        }
        server.route("DELETE", "/v1/stage/message") { [self] _ in
            lock.lock(); stage = ""; lock.unlock()
            return HTTPResponse(status: 204)
        }
        registerTimerRoutes()
    }

    // MARK: Timers

    private func registerTimerRoutes() {
        server.route("GET", "/v1/timers") { [self] _ in
            lock.lock(); let ts = timers; lock.unlock()
            return Self.json(ts.map { $0.configJSON })
        }
        server.route("GET", "/v1/timers/current") { [self] _ in
            let now = Date()
            lock.lock(); let ts = timers; lock.unlock()
            return Self.json(ts.map { $0.currentJSON(now) })
        }
        for (n, t) in timers.enumerated() {
            for op in ["start", "stop", "reset"] {
                server.route("GET", "/v1/timer/\(t.uuid)/\(op)") { [self] _ in
                    let now = Date()
                    lock.lock(); timers[n].apply(op, now); lock.unlock()
                    return HTTPResponse(status: 204)
                }
            }
        }
    }
}

/// One simulated timer: countdown (duration) or elapsed (duration nil).
private struct SimTimer {
    let uuid: String
    let name: String
    let duration: Int?
    let allowsOverrun: Bool
    var accumulated: TimeInterval = 0
    var startedAt: Date?

    func elapsed(_ now: Date) -> TimeInterval { accumulated + (startedAt.map { now.timeIntervalSince($0) } ?? 0) }

    /// Shown seconds and ProPresenter-style state word.
    func reading(_ now: Date) -> (seconds: Int, state: String) {
        let e = Int(elapsed(now))
        guard let duration else { return (e, startedAt == nil ? "stopped" : "running") }
        let left = duration - e
        if left > 0 { return (left, startedAt == nil ? "stopped" : "running") }
        if allowsOverrun { return (left, startedAt == nil ? "overran" : "overrunning") }
        return (0, "complete")
    }

    mutating func apply(_ op: String, _ now: Date) {
        switch op {
        case "start": if startedAt == nil { startedAt = now }
        case "stop": accumulated = elapsed(now); startedAt = nil
        default: accumulated = 0; if startedAt != nil { startedAt = now }
        }
    }

    var configJSON: [String: Any] {
        var o: [String: Any] = ["id": ["uuid": uuid, "name": name, "index": 0], "allows_overrun": allowsOverrun]
        if let duration { o["countdown"] = ["duration": duration] } else {
            o["elapsed"] = ["start_time": 0, "end_time": 0, "has_end_time": false]
        }
        return o
    }

    func currentJSON(_ now: Date) -> [String: Any] {
        let r = reading(now)
        let a = abs(r.seconds)
        let text = String(format: "%@%02d:%02d:%02d", r.seconds < 0 ? "-" : "", a / 3600, a / 60 % 60, a % 60)
        return ["id": ["uuid": uuid, "name": name, "index": 0], "time": text, "state": r.state]
    }
}

/// Renders a simulated slide (white lyrics on a dark gradient, 480 x 270) as JPEG, like a ProPresenter thumbnail.
enum SimSlideRenderer {
    private static let cache = SimpleLock()
    nonisolated(unsafe) private static var rendered: [String: Data] = [:]

    static func jpeg(text: String) -> Data? {
        cache.lock(); if let d = rendered[text] { cache.unlock(); return d }; cache.unlock()
        let w = 480, h = 270
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let colors = [CGColor(red: 0.07, green: 0.09, blue: 0.16, alpha: 1), CGColor(red: 0.02, green: 0.02, blue: 0.04, alpha: 1)]
        if let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])
        }
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 24, nil)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 4
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            .paragraphStyle: style,
        ])
        let setter = CTFramesetterCreateWithAttributedString(attr)
        let box = CGSize(width: CGFloat(w - 48), height: CGFloat(h - 40))
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, box, nil)
        let rect = CGRect(x: 24, y: (CGFloat(h) - fit.height) / 2, width: box.width, height: fit.height + 2)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
        guard let img = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let d = out as Data
        cache.lock(); rendered[text] = d; cache.unlock()
        return d
    }
}
