// In-process ProPresenter simulator: a 12-slide "Amazing Grace" deck on 127.0.0.1.
import Foundation

public final class SimProPresenterServer: @unchecked Sendable {
    private let server: MiniHTTPServer
    private let lock = SimpleLock()
    private var index = 3
    private var stage = "Repeat chorus ×2"

    private static let presentationUUID = "SIM-PRES-AMAZING-GRACE"
    private static let name = "Amazing Grace"
    private static let deck: [String] = [
        "Amazing grace! How sweet the sound,\nThat saved a wretch like me!",
        "'Twas grace that taught\nmy heart to fear,",
        "And grace my fears relieved;\nHow precious did that grace appear",
        "I once was lost,\nbut now am found",
        "Was blind,\nbut now I see",
        "The hour I first believed!",
        "Through many dangers, toils and snares,\nI have already come;",
        "'Tis grace hath brought me safe thus far,\nAnd grace will lead me home.",
        "The Lord has promised good to me,\nHis word my hope secures;",
        "He will my shield and portion be,\nAs long as life endures.",
        "When we've been there ten thousand years,\nBright shining as the sun,",
        "We've no less days to sing God's praise\nThan when we'd first begun.",
    ]

    public init(port: UInt16) {
        server = MiniHTTPServer(port: port, loopbackOnly: true)
        registerRoutes()
    }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }

    private static func slideJSON(_ i: Int) -> Any {
        guard i >= 0 && i < deck.count else { return NSNull() }
        return ["text": deck[i], "notes": "", "uuid": "sim-slide-\(i + 1)"] as [String: Any]
    }

    private static func json(_ o: Any) -> HTTPResponse {
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
        return .json(d)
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
            let slides = Self.deck.enumerated().map { (i, t) -> [String: Any] in
                ["enabled": true, "notes": "", "text": t, "label": "Slide \(i + 1)"]
            }
            return Self.json(["presentation": ["id": ["uuid": Self.presentationUUID, "name": Self.name, "index": 0],
                                               "groups": [["name": "Verses", "color": NSNull(), "slides": slides]]]])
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
    }
}

/// NSLock wrapper without the async-context availability annotation (critical sections never suspend).
final class SimpleLock: @unchecked Sendable {
    private let l = NSLock()
    func lock() { l.lock() }
    func unlock() { l.unlock() }
}
