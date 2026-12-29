import SwiftUI
import AppKit

// The coil from the website. One turn is one day: noon at the top, midnight at
// the bottom, clockwise. Today is the ring in front and the past swings away
// behind it. Scene.swift draws it; the camera here is the same one, for
// pointing and for placing things on it.

/// One stretch of work, placed by day (0 is today, -1 yesterday) and hour.
struct CoilMark: Identifiable, Equatable {
    let jobID: UUID
    let day: Int
    let from: Double, to: Double
    /// Paid hours. Shorter than the span when there was a break.
    let worked: Double
    var lane: Double = 0
    let color: Color
    var live = false
    var id: String { "\(jobID)/\(day)/\(live)" }
}

struct CoilCamera {
    var center: CGPoint
    var radius: CGFloat
    var focus: Double

    static let pitch = 0.40, distance = 3.5, far = 38.0, bend = 0.072
    static let sweep = (x: 0.985, y: 0.17), eyeY = 0.16

    struct Spot { let point: CGPoint; let scale: CGFloat; let ago: Double }

    /// Where a day and hour land in the window, or nil when out of sight.
    func spot(_ day: Double, _ hour: Double, lane: Double = 0) -> Spot? {
        let ago = focus - day + 1 - hour / 24
        guard ago > -0.98, ago < Self.far else { return nil }
        let (dx, dy) = Self.sweep, D = Self.distance
        let al = max(ago, 0) * Self.bend, R = Self.pitch / Self.bend, phi = (hour - 12) / 24 * 2 * .pi
        let q = (1 + lane * 0.135) * (1 + max(-ago, 0) * 0.9)
        let x = sin(phi) * q, y = cos(phi) * q, a = x * dx + y * dy, b = -x * dy + y * dx
        let px = dx * R * (1 - cos(al)) + a * dx * cos(al) - b * dy
        let py = dy * R * (1 - cos(al)) + a * dy * cos(al) + b * dx
        let pz = -R * sin(al) - min(ago, 0) * Self.pitch + a * sin(al)
        // The eye sits a little above the middle, looking at it.
        let len = hypot(Self.eyeY, D), fy = -Self.eyeY / len, fz = -D / len
        let vy = py - Self.eyeY, vz = pz - D
        let w = vy * fy + vz * fz
        guard w > 0.15 else { return nil }
        let up = vy * -fz + vz * fy, k = Double(radius) * D / w
        return Spot(point: CGPoint(x: center.x + px * k, y: center.y - up * k), scale: k, ago: ago)
    }

    static func fade(_ ago: Double) -> Double {
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        return smooth(-0.95, -0.05, ago) * (1 - smooth(20, 36, ago))
    }
}

struct Coil: View, Animatable {
    var center: CGPoint
    var radius: CGFloat
    var focus: Double
    /// Seconds into the wave that runs back through the days when a clock
    /// starts or stops.
    var wave: Double
    let marks: [CoilMark]
    /// The hour now, for the sun or moon riding on today's ring.
    let hour: Double
    let hover: String?
    let burst: String?
    let waveColor: Color

    var animatableData: AnimatablePair<Double, AnimatablePair<CGFloat, Double>> {
        get { .init(focus, .init(radius, wave)) }
        set { focus = newValue.first; radius = newValue.second.first; wave = newValue.second.second }
    }

    var body: some View {
        SceneView(state: SceneState(center: center, radius: radius, focus: focus, hour: hour, marks: marks, hover: hover, wave: wave, waveColor: waveColor, burst: burst))
            .accessibilityHidden(true)
    }
}

/// Sparks drifting off the end of a running shift, for a few seconds when it
/// starts or the window comes forward. Left going they would have the whole
/// screen redrawn at every refresh, all day.
struct Sparks: NSViewRepresentable {
    let color: NSColor
    func makeNSView(context: Context) -> Plume { Plume() }
    func updateNSView(_ v: Plume, context: Context) { v.color = color }

    final class Plume: NSView {
        private let air = CAEmitterLayer()
        private var watch: NSObjectProtocol?, rest: DispatchWorkItem?
        var color = NSColor.white { didSet { if color != oldValue { light() } } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            air.renderMode = .additive
            air.birthRate = 0
            layer?.addSublayer(air)
        }
        required init?(coder: NSCoder) { nil }
        deinit { watch.map(NotificationCenter.default.removeObserver); rest?.cancel() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch.map(NotificationCenter.default.removeObserver); watch = nil
            guard let window else { return }
            watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in self?.fly() }
            fly()
        }
        private func fly() {
            rest?.cancel()
            air.isHidden = false; air.birthRate = 1; air.beginTime = CACurrentMediaTime()
            let stop = DispatchWorkItem { [weak self] in
                self?.air.birthRate = 0
                // Once the last one has faded there is nothing left to animate.
                let hide = DispatchWorkItem { [weak self] in self?.air.isHidden = true }
                self?.rest = hide
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: hide)
            }
            rest = stop
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: stop)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            air.frame = bounds; air.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
            light()
        }
        private static let dot: CGImage? = {
            guard let g = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let fade = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 0.4, 1])
            else { return nil }
            g.drawRadialGradient(fade, startCenter: CGPoint(x: 16, y: 16), startRadius: 0, endCenter: CGPoint(x: 16, y: 16), endRadius: 16, options: [])
            return g.makeImage()
        }()
        private func light() {
            guard bounds.width > 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let c = CAEmitterCell(), r = bounds.width
            c.contents = Self.dot
            c.color = (color.usingColorSpace(.sRGB)?.blended(withFraction: 0.3, of: .white) ?? color).cgColor
            c.birthRate = 20; c.lifetime = 2.2; c.lifetimeRange = 0.4
            c.velocity = r * 0.19; c.velocityRange = r * 0.12; c.emissionRange = .pi * 2; c.yAcceleration = r * 0.03
            c.scale = r * 0.045 / 32; c.scaleRange = c.scale * 0.4; c.scaleSpeed = -c.scale * 0.25; c.alphaSpeed = -0.45
            air.emitterCells = [c]
        }
    }
}

/// Scrolling, dragging, pointing and clicking on the coil.
struct CoilPointer: NSViewRepresentable {
    var onTravel: (_ days: Double) -> Void
    var onSettle: () -> Void
    /// A mouse wheel that clicks round: whole days, never part of one.
    var onNotch: (_ days: Int) -> Void
    var onPoint: (CGPoint?) -> Void
    var onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ v: Pad, context: Context) { v.act = self }

    final class Pad: NSView {
        var act: CoilPointer?
        private var last: NSPoint?, moved = false, settle: DispatchWorkItem?
        private var owed = 0.0, paying = false, paid = 0.0
        /// A trackpad reports far more often than the picture changes, so its
        /// steps are added up and handed over once per picture.
        private func travel(_ d: Double) {
            owed += d
            guard !paying else { return }
            paying = true
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, paid + 1.0 / 75 - CACurrentMediaTime())) { [weak self] in self?.pay() }
        }
        private func pay() {
            let d = owed
            owed = 0; paying = false; paid = CACurrentMediaTime()
            if d != 0 { act?.onTravel(d) }
        }
        override var isFlipped: Bool { true }
        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
            super.updateTrackingAreas()
        }
        private func at(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow, from: nil) }
        private func settleSoon(_ t: Double) {
            settle?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.pay(); self?.act?.onSettle() }
            settle = w
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
        }
        override func scrollWheel(with e: NSEvent) {
            let d = abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) ? e.scrollingDeltaY : -e.scrollingDeltaX
            guard d != 0 else { return }
            guard e.hasPreciseScrollingDeltas else {
                // One click of the wheel can report anything from 0.1 to 10,
                // depending on how fast it is spun. Moving by that much either
                // sprang straight back or leapt over days.
                settle?.cancel(); settle = nil; owed = 0
                act?.onNotch(Self.days(d))
                return
            }
            travel(-d * 0.012)
            settleSoon(0.16)
        }
        /// A click is a day, and a hard spin up to three.
        static func days(_ d: Double) -> Int { (d > 0 ? -1 : 1) * min(3, max(1, Int(abs(d) / 4))) }
        override func mouseMoved(with e: NSEvent) { act?.onPoint(at(e)) }
        override func mouseExited(with e: NSEvent) { act?.onPoint(nil) }
        override func mouseDown(with e: NSEvent) { last = at(e); moved = false; settle?.cancel() }
        override func mouseDragged(with e: NSEvent) {
            guard let l = last else { return }
            let p = at(e)
            if !moved, hypot(p.x - l.x, p.y - l.y) < 4 { return }
            moved = true
            travel(-(p.x - l.x) * 0.011)
            last = p
        }
        override func mouseUp(with e: NSEvent) {
            if moved { pay(); act?.onSettle() } else { act?.onClick(at(e)) }
            last = nil
        }
    }
}
