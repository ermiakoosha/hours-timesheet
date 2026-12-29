import SwiftUI
import AppKit

/// Numerals drawn with one line each, so any digit bends into the next. The
/// movement is handed to Core Animation, so a running clock costs the app
/// next to nothing.
struct Digits: NSViewRepresentable {
    let text: String
    /// How many figures at the end are set small: the seconds.
    var small = 0
    var dimmed = false

    func makeNSView(context: Context) -> DigitsView { DigitsView() }
    func updateNSView(_ view: DigitsView, context: Context) {
        view.set(text, small: small)
        view.alphaValue = dimmed ? 0.62 : 1
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DigitsView, context: Context) -> CGSize? {
        let r = DigitsView.width(text, small: small) / DigitsView.boxHeight
        let w = proposal.width ?? 200, h = proposal.height ?? 80
        let fit = min(h, w / r)
        return CGSize(width: fit * r, height: fit)
    }
}

final class DigitsView: NSView {
    private struct Cell { let layer: CAShapeLayer; var ch: Character }
    private let stage = CALayer()
    private var cells: [Cell?] = []
    private var shape = "", shown = ""

    static let weight: CGFloat = 8
    static var boxHeight: CGFloat { 100 + weight }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(stage)
        stage.anchorPoint = .zero
        stage.actions = ["transform": NSNull(), "position": NSNull(), "sublayers": NSNull()]
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    private static func scale(_ i: Int, of count: Int, small: Int) -> CGFloat {
        small > 0 && i >= count - small - 1 ? 0.46 : 1
    }
    private static func advance(_ ch: Character) -> CGFloat { ch == ":" ? 25 : ch == "." ? 20 : 72 }

    static func width(_ text: String, small: Int) -> CGFloat {
        let n = text.count
        return text.enumerated().reduce(weight) { $0 + advance($1.element) * scale($1.offset, of: n, small: small) } - 10
    }

    func set(_ text: String, small: Int) {
        guard text != shown || small != 0 && shape.isEmpty else { return }
        let next = String(text.map { $0.isNumber ? "0" : $0 }) + "/\(small)"
        defer { shown = text }
        guard next == shape else { shape = next; build(text, small: small); needsLayout = true; return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || window?.occlusionState.contains(.visible) != true
        for (i, ch) in text.enumerated() {
            guard var cell = cells[i], cell.ch != ch else { continue }
            let to = Stroke.path(ch), from = cell.layer.presentation()?.path ?? cell.layer.path
            CATransaction.begin(); CATransaction.setDisableActions(true)
            cell.layer.path = to
            CATransaction.commit()
            if !still {
                let a = CABasicAnimation(keyPath: "path")
                a.fromValue = from; a.toValue = to; a.duration = 0.42
                a.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                cell.layer.add(a, forKey: "bend")
            }
            cell.ch = ch; cells[i] = cell
        }
    }

    private func build(_ text: String, small: Int) {
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        cells = []
        var x = Self.weight / 2
        for (i, ch) in text.enumerated() {
            let k = Self.scale(i, of: text.count, small: small)
            let l = CAShapeLayer()
            l.fillColor = nil
            l.strokeColor = NSColor.white.withAlphaComponent(k < 1 ? 0.8 : 1).cgColor
            l.lineCap = .round; l.lineJoin = .round
            l.contentsScale = window?.backingScaleFactor ?? 2
            l.anchorPoint = .zero
            l.setAffineTransform(CGAffineTransform(translationX: x, y: (1 - k) * 100 + Self.weight / 2).scaledBy(x: k, y: k))
            let dots = ch == ":" || ch == "."
            l.lineWidth = Self.weight * (dots ? 1.5 : 1) * (k < 1 ? 1.35 : 1)
            l.path = dots ? Stroke.dots(ch) : Stroke.path(ch)
            stage.addSublayer(l)
            cells.append(dots ? nil : Cell(layer: l, ch: ch))
            x += Self.advance(ch) * k
        }
    }

    override func layout() {
        super.layout()
        let w = Self.width(shown, small: Int(shape.split(separator: "/").last ?? "0") ?? 0)
        guard w > 0 else { return }
        let k = min(bounds.height / Self.boxHeight, bounds.width / w)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stage.setAffineTransform(CGAffineTransform(translationX: (bounds.width - w * k) / 2,
                                                   y: (bounds.height - Self.boxHeight * k) / 2).scaledBy(x: k, y: k))
        CATransaction.commit()
    }
}

/// The figures themselves, same drawings as the website's. Each becomes the
/// same number of points along its line, which is what lets one bend into another.
private enum Stroke {
    private static let source: [Character: String] = [
        "0": "M30 3 C10 3 5 24 5 50 C5 76 10 97 30 97 C50 97 55 76 55 50 C55 24 50 3 30 3",
        "1": "M12 22 C22 18 30 12 34 3 L34 34 L34 66 L34 97",
        "2": "M7 27 C7 11 17 3 30 3 C44 3 53 12 53 26 C53 46 24 66 6 97 L55 97",
        "3": "M9 14 C14 7 21 3 30 3 C43 3 51 11 51 24 C51 38 41 46 26 47 C43 47 55 56 55 71 C55 87 44 97 29 97 C18 97 10 92 5 82",
        "4": "M43 97 L43 50 L43 3 L4 71 L57 71",
        "5": "M50 3 L14 3 L10 44 C16 38 23 36 31 36 C46 36 55 48 55 65 C55 85 44 97 28 97 C18 97 10 93 5 84",
        "6": "M47 9 C42 5 37 3 32 3 C14 3 5 24 5 58 C5 83 14 97 30 97 C45 97 55 85 55 67 C55 50 46 39 32 39 C18 39 8 49 5 64",
        "7": "M5 3 L55 3 C40 32 26 62 21 97",
        "8": "M30 46 C18 42 10 36 10 24 C10 11 18 3 30 3 C42 3 50 11 50 24 C50 36 42 42 30 46 C15 51 5 58 5 72 C5 88 15 97 30 97 C45 97 55 88 55 72 C55 58 45 51 30 46",
        "9": "M13 91 C18 95 23 97 28 97 C46 97 55 76 55 42 C55 17 46 3 30 3 C15 3 5 15 5 33 C5 50 14 61 28 61 C42 61 52 51 55 36",
    ]
    private static let count = 48
    private static var made: [Character: CGPath] = [:]

    static func dots(_ ch: Character) -> CGPath {
        let p = CGMutablePath()
        for (x, y) in ch == ":" ? [(8.0, 34.0), (8, 74)] : [(6, 96)] {
            p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + 0.1))
        }
        return p
    }

    static func path(_ ch: Character) -> CGPath {
        if let p = made[ch] { return p }
        var dense: [CGPoint] = []
        let tokens = (source[ch] ?? "M12 52 L48 52").split(separator: " ")
        var i = 0
        func pair(_ command: Bool) -> CGPoint {
            let x = Double(command ? tokens[i].dropFirst() : tokens[i][...])!, y = Double(tokens[i + 1])!
            i += 2
            return CGPoint(x: x, y: y)
        }
        while i < tokens.count {
            let kind = tokens[i].first!, a = pair(true)
            guard let from = dense.last, kind != "M" else { dense.append(a); continue }
            let b = kind == "C" ? pair(false) : a, end = kind == "C" ? pair(false) : a
            for step in 1...40 {
                let t = Double(step) / 40, u = 1 - t
                if kind == "L" {
                    dense.append(CGPoint(x: from.x + (end.x - from.x) * t, y: from.y + (end.y - from.y) * t))
                } else {
                    let w = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                    dense.append(CGPoint(x: from.x * w.0 + a.x * w.1 + b.x * w.2 + end.x * w.3,
                                         y: from.y * w.0 + a.y * w.1 + b.y * w.2 + end.y * w.3))
                }
            }
        }
        var along = [0.0]
        for k in 1..<dense.count { along.append(along[k - 1] + hypot(dense[k].x - dense[k - 1].x, dense[k].y - dense[k - 1].y)) }
        let out = CGMutablePath()
        var at = 0
        for k in 0..<count {
            let want = along.last! * Double(k) / Double(count - 1)
            while at < dense.count - 2, along[at + 1] < want { at += 1 }
            let span = along[at + 1] - along[at], t = span > 0 ? min(1, (want - along[at]) / span) : 0
            let q = CGPoint(x: dense[at].x + (dense[at + 1].x - dense[at].x) * t, y: dense[at].y + (dense[at + 1].y - dense[at].y) * t)
            if k == 0 { out.move(to: q) } else { out.addLine(to: q) }
        }
        made[ch] = out
        return out
    }
}
