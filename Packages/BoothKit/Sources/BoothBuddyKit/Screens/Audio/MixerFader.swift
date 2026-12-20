// Touch-safe vertical fader for the banked mixer.
// Hard rules: no jump-to-tap (touching the empty track never moves it); a drag starts only when the touch lands in
// the 56 x 56 pt hit area around the 44 x 44 pt thumb; movement is relative to the grab point; 6 pt vertical locks
// the fader, 10 pt sideways first gives the touch to the page swipe; holding still 0.4 s, or drifting more than 40 pt
// sideways while dragging, switches to fine mode (1/4 speed) with a light haptic. Unity (0 dB) tick at p = 0.75.
// The gesture is a UIKit recognizer so it can fail early and leave horizontal swipes to the enclosing pager.
import SwiftUI
import UIKit
import BoothDesign
import BoothProtocol

struct MixerFader: View {
    let value: Double
    let enabled: Bool
    var compact = false
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void

    static let thumb: CGFloat = 44
    static let hit: CGFloat = 56
    static let capWidth: CGFloat = 40
    static let marks: [Double] = [10, 0, -10, -20, -30, -50, -90]

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let w = g.size.width
            let travel = max(1, h - Self.thumb)
            let p = CGFloat(min(1, max(0, value)))
            let thumbY = Self.thumb / 2 + (1 - p) * travel
            // Scale labels sit in the margin left of the cap when the strip is wide enough.
            let margin = (w - Self.capWidth) / 2
            ZStack(alignment: .top) {
                // Slot
                Capsule().fill(ConsoleTone.glass)
                    .overlay(Capsule().stroke(Color.white.opacity(0.06), lineWidth: 1))
                    .frame(width: 6)
                    .padding(.vertical, Self.thumb / 2 - 4)
                Capsule().fill(enabled ? Theme.Palette.accent.opacity(0.35) : Theme.Palette.text3.opacity(0.25))
                    .frame(width: 2, height: max(0, h - Self.thumb / 2 - thumbY))
                    .offset(y: thumbY)
                ForEach(Self.marks, id: \.self) { db in
                    let y = Self.thumb / 2 + (1 - CGFloat(X32Taper.position(db: db))) * travel
                    let unity = db == 0
                    HStack(spacing: 0) {
                        if margin >= 11 {
                            Text(db <= -90 ? "∞" : "\(Int(db))")
                                .font(.system(size: 7.5, weight: unity ? .bold : .medium).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .foregroundStyle(unity ? Theme.Palette.text : Theme.Palette.text3)
                                .frame(width: margin - 1, alignment: .trailing)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: w, height: 10)
                    .offset(y: y - 5)
                    Rectangle().fill(unity ? Theme.Palette.text2 : Theme.Palette.hairlineStrong)
                        .frame(width: unity ? 22 : 14, height: unity ? 2 : 1)
                        .offset(y: y - (unity ? 1 : 0.5))
                }
                .accessibilityHidden(true)
                FaderCap(enabled: enabled, width: Self.capWidth, height: compact ? 36 : Self.thumb)
                    .offset(y: thumbY - (compact ? 18 : Self.thumb / 2))
            }
            .frame(maxWidth: .infinity)
            .overlay {
                FaderTouchSurface(value: value, enabled: enabled, travel: travel, onChange: onChange, onEnd: onEnd)
            }
        }
        .frame(minWidth: Self.hit)
        .accessibilityElement()
        .accessibilityLabel("Fader")
        .accessibilityValue(X32Taper.label(value))
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            let d = X32Taper.db(value)
            let next = X32Taper.position(db: (d.isFinite ? d : -90) + (dir == .increment ? 1 : -1))
            onEnd(next)
        }
    }
}

/// Transparent UIKit layer that owns the fader gesture.
private struct FaderTouchSurface: UIViewRepresentable {
    let value: Double
    let enabled: Bool
    let travel: CGFloat
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let r = FaderGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        r.coordinator = context.coordinator
        v.addGestureRecognizer(r)
        context.coordinator.recognizer = r
        return v
    }

    func updateUIView(_ view: UIView, context: Context) {
        let c = context.coordinator
        c.boardValue = value
        c.travel = travel
        c.onChange = onChange
        c.onEnd = onEnd
        c.recognizer?.isEnabled = enabled
    }

    final class Coordinator: NSObject, FaderGestureTarget {
        var boardValue = 0.0
        var travel: CGFloat = 1
        var onChange: (Double) -> Void = { _ in }
        var onEnd: (Double) -> Void = { _ in }
        weak var recognizer: FaderGestureRecognizer?
        /// Value at the grab point, then moved by relative deltas only.
        var current = 0.0
        private var lastHapticSide: Bool?

        /// 56 x 56 hit area around the thumb's current centre.
        func thumbHitRect(in bounds: CGRect) -> CGRect {
            let p = CGFloat(min(1, max(0, boardValue)))
            let cy = MixerFader.thumb / 2 + (1 - p) * travel
            return CGRect(x: bounds.midX - MixerFader.hit / 2, y: cy - MixerFader.hit / 2, width: MixerFader.hit, height: MixerFader.hit)
        }

        func grab() {
            current = boardValue
            lastHapticSide = current >= X32Taper.unity
        }

        func move(dy: CGFloat, fine: Bool) {
            let scale = fine ? 0.25 : 1.0
            current = min(1, max(0, current - Double(dy / max(1, travel)) * scale))
            // A light tick when crossing unity (0 dB).
            let side = current >= X32Taper.unity
            if let last = lastHapticSide, last != side { Haptics.light() }
            lastHapticSide = side
            onChange(current)
        }

        func finish() { onEnd(current) }

        /// State changes are handled inside the recognizer (it calls grab / move / finish directly).
        @objc func handle(_ r: FaderGestureRecognizer) {}
    }
}

/// Fails at once outside the thumb hit area; begins after 6 pt vertical; fails after 10 pt sideways before that.
final class FaderGestureRecognizer: UIGestureRecognizer {
    weak var coordinator: FaderGestureTarget?

    static let lockVertical: CGFloat = 6
    static let yieldHorizontal: CGFloat = 10
    static let fineLateral: CGFloat = 40
    static let fineHold: TimeInterval = 0.4

    private var start: CGPoint = .zero
    private var last: CGPoint = .zero
    private var lateral: CGFloat = 0
    private var fine = false
    private var stillTimer: Timer?
    private var tracking: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking == nil, touches.count == 1, let t = touches.first, let view, let c = coordinator else {
            if tracking == nil { state = .failed }
            return
        }
        let p = t.location(in: view)
        guard c.thumbHitRect(in: view.bounds).contains(p) else {
            state = .failed   // empty track: never moves the fader
            return
        }
        tracking = t
        start = p; last = p; lateral = 0; fine = false
        c.grab()
        restartStillTimer()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracking, touches.contains(t), let view, let c = coordinator else { return }
        let p = t.location(in: view)
        let dx = p.x - start.x, dy = p.y - start.y
        if state == .possible {
            if abs(dx) >= Self.yieldHorizontal && abs(dx) > abs(dy) {
                state = .failed   // a sideways swipe belongs to the pager
                return
            }
            guard abs(dy) >= Self.lockVertical else { return }
            state = .began
        } else {
            state = .changed
            lateral += abs(p.x - last.x)
            if !fine && lateral > Self.fineLateral { enterFine() }
        }
        if hypot(p.x - last.x, p.y - last.y) > 2 { restartStillTimer() }
        c.move(dy: p.y - last.y, fine: fine)
        last = p
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracking, touches.contains(t) else { return }
        if state == .began || state == .changed {
            coordinator?.finish()
            state = .ended
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracking, touches.contains(t) else { return }
        if state == .began || state == .changed {
            coordinator?.finish()   // the last value the operator saw is sent as final
            state = .cancelled
        } else {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        stillTimer?.invalidate(); stillTimer = nil
        tracking = nil
        fine = false
        lateral = 0
    }

    private func restartStillTimer() {
        stillTimer?.invalidate()
        guard !fine else { return }
        stillTimer = Timer.scheduledTimer(withTimeInterval: Self.fineHold, repeats: false) { [weak self] _ in
            guard let self, self.tracking != nil, !self.fine else { return }
            self.enterFine()
        }
    }

    private func enterFine() {
        fine = true
        stillTimer?.invalidate(); stillTimer = nil
        Haptics.light()
    }
}

/// Lets the recognizer talk to the representable's coordinator.
protocol FaderGestureTarget: AnyObject {
    func thumbHitRect(in bounds: CGRect) -> CGRect
    func grab()
    func move(dy: CGFloat, fine: Bool)
    func finish()
}
