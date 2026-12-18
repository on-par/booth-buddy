// Realistic sample state matching Pixel's mockups. Used by stubs, previews and simulators.
import Foundation

public enum SampleData {
    public static let mixer = MixerState(channels: [
        MixerChannel(id: 1, name: "Pastor Dan", role: "Lapel", muted: false, fader: 0.75),
        MixerChannel(id: 3, name: "Sarah", role: "Vocal", muted: false, fader: 0.72),
        MixerChannel(id: 5, name: "Marcus", role: "Keys", muted: true, fader: 0.68),
        MixerChannel(id: 7, name: "Handheld", role: nil, muted: true, fader: 0.70),
        MixerChannel(id: 9, name: "Acoustic", role: "Guitar", muted: false, fader: 0.66),
        MixerChannel(id: 11, name: "Bass", role: "DI", muted: false, fader: 0.64),
        MixerChannel(id: 13, name: "Kick", role: "Drums", muted: false, fader: 0.70),
        MixerChannel(id: 15, name: "Playback", role: "Media", muted: true, fader: 0.60),
    ])

    public static let pp = PPState(
        presentationName: "Amazing Grace", slideIndex: 3, slideCount: 12,
        current: Slide(text: "I once was lost,\nbut now am found", uuid: "sample-slide-4"),
        next: Slide(text: "Was blind,\nbut now I see", uuid: "sample-slide-5"),
        stageMessage: "Repeat chorus ×2", stageMessageFrom: nil)

    /// Sunday 10:30 rundown. Start times are relative to `base` (epoch ms of the service start).
    public static func pco(base: Int64 = nowMs() - 5 * 60_000 - 78_000, current: Int = 1) -> PCOState {
        let specs: [(String, PlanItemKind, Int, String?)] = [
            ("Holy, Holy, Holy", .song, 270, "Worship"),
            ("Amazing Grace", .song, 300, "Worship"),
            ("Announcements", .item, 240, "Host"),
            ("Sermon · Pastor Dan", .item, 1920, "Message"),
            ("Grace That Finds Us", .song, 300, "Worship"),
            ("Offering", .item, 240, "Giving"),
            ("Response", .song, 270, "Worship"),
            ("Benediction", .item, 120, "Pastor Dan"),
            ("Dismissal", .media, 180, "Walk-out loop"),
        ]
        var t = base
        var items: [PlanItem] = []
        for (i, s) in specs.enumerated() {
            let status: PlanItemStatus = i < current ? .done : (i == current ? .current : .upcoming)
            items.append(PlanItem(id: "item-\(i + 1)", title: s.0, kind: s.1, lengthSec: s.2, scheduledStartMs: t,
                                  detail: s.3, status: status))
            t += Int64(s.2) * 1000
        }
        let liveStart = items[current].scheduledStartMs
        return PCOState(serviceLabel: "Sunday · 10:30 AM service", items: items, currentItemId: items[current].id,
                        currentIndex: current, liveStartMs: liveStart, controllerName: nil, canControl: true)
    }

    public static let team = TeamState(members: [
        TeamMember(id: "tm-1", name: "You", position: "Producer", status: "C"),
        TeamMember(id: "tm-2", name: "Marcus", position: "Audio FOH", status: "C"),
        TeamMember(id: "tm-3", name: "Priya", position: "Broadcast", status: "C"),
        TeamMember(id: "tm-4", name: "Sarah", position: "ProPresenter", status: "C"),
        TeamMember(id: "tm-5", name: "Jordan", position: "Camera", status: "C"),
        TeamMember(id: "tm-6", name: "Chris", position: "Lighting", status: "C"),
    ])

    public static func atem() -> ATEMState {
        ATEMState(model: "ATEM Mini Pro ISO", programInput: 1, previewInput: 2,
                  inputs: (1...4).map { ATEMInput(id: $0, shortName: "CAM\($0)", longName: "Camera \($0)") },
                  streaming: true, recording: true, streamDurationSec: 2538, recordDurationSec: 2538, asOfMs: nowMs())
    }

    public static let lightCues: [LightCue] = [
        LightCue(id: "walkin", name: "Walk-in", subtitle: "House half"),
        LightCue(id: "worship", name: "Worship", subtitle: "Warm wash"),
        LightCue(id: "sermon", name: "Sermon", subtitle: "Pulpit special"),
        LightCue(id: "response", name: "Response", subtitle: "Low blue"),
        LightCue(id: "dismissal", name: "Dismissal", subtitle: "House full"),
    ]

    public static let lighting = LightingState(cues: lightCues, lastCueId: "worship", lastSentMs: nil, confirmed: false)

    public static let talkTargets: [TalkTarget] = [
        TalkTarget(id: "band", name: "Band IEM", detail: "6 musicians"),
        TalkTarget(id: "pastor", name: "Pastor", detail: "Pastor Dan IEM"),
        TalkTarget(id: "booth", name: "Booth", detail: "Booth wedge"),
    ]

    public static let listenMixes: [ListenMix] = [
        ListenMix(id: "foh", name: "FOH"),
        ListenMix(id: "broadcast", name: "Broadcast"),
        ListenMix(id: "band", name: "Band IEM"),
    ]

    public static let clientConfig = ClientConfig(talkTargets: talkTargets, listenMixes: listenMixes, pttMaxSec: 30,
                                                  hbIntervalMs: 250, hbTimeoutMs: 750, talkbackArmed: true)

    public static let links: [LinkStatus] = LinkID.allCases.map { LinkStatus(id: $0, status: .sim, detail: "Simulator") }

    public static func snapshot() -> BoothSnapshot {
        BoothSnapshot(mixer: mixer, pp: pp, pco: pco(), team: team, atem: atem(), lighting: lighting, links: links,
                      presence: [Peer(clientId: "sample-me", name: "You", role: "producer", online: true),
                                 Peer(clientId: "sample-dan", name: "Pastor Dan", role: "pastor", online: true),
                                 Peer(clientId: "sample-sarah", name: "Sarah · WL", role: "worship", online: true)],
                      ptt: PTTState())
    }

    public static func flight(now: Int64 = nowMs()) -> [FlightEntry] {
        [
            FlightEntry(id: "f-4", ts: now - 60_000, kind: .issue, source: .producer, text: "Handheld mic cut out", author: "You"),
            FlightEntry(id: "f-3", ts: now - 282_000, kind: .moment, source: .producer, text: "Congregation standing", author: "You"),
            FlightEntry(id: "f-2", ts: now - 408_000, kind: .issue, source: .producer, text: "Stream bitrate dipped", author: "You"),
            FlightEntry(id: "f-1", ts: now - 770_000, kind: .moment, source: .producer, text: "Service started on time", author: "You"),
        ]
    }

    public static func chat(now: Int64 = nowMs()) -> [ChatMessage] {
        [
            ChatMessage(id: "c-1", channelId: "booth", fromClientId: "sample-sarah", fromName: "Sarah · WL",
                        text: "Going to repeat the chorus twice", ts: now - 90_000),
            ChatMessage(id: "c-2", channelId: "booth", fromClientId: "sample-dan", fromName: "Pastor Dan",
                        text: "Lapel feels quiet on my end", ts: now - 30_000),
        ]
    }
}
