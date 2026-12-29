import SwiftUI
import AppKit

/// A day laid out left to right, midnight to midnight. Pull either end of a
/// shift to change it, or draw one on an empty day. Quarter hours.
struct Track: View {
    @Binding var draft: DayEntry
    let color: Color
    /// A clock running on this day, as hours from its midnight.
    var live: ClosedRange<Double>?

    private enum Hold { case start, end, new(Double) }
    @State private var hold: Hold?
    @State private var preview: (from: Double, to: Double)?
    @State private var over = false

    private var shift: (from: Double, to: Double)? {
        if let preview { return preview }
        guard let s = draft.start, let e = draft.end else { return nil }
        let midnight = Calendar.current.startOfDay(for: draft.date)
        let from = s.timeIntervalSince(midnight) / 3600
        var to = e.timeIntervalSince(midnight) / 3600
        if to < from { to += 24 }
        return (from, to)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(over ? 0.08 : 0.05))
                ForEach(1..<4) { i in
                    Rectangle().fill(.white.opacity(0.14)).frame(width: 1).offset(x: w * CGFloat(i) / 4)
                }
                if let live {
                    bar(live.lowerBound, live.upperBound, w, 12).opacity(0.75)
                }
                if let s = shift {
                    bar(s.from, s.to, w, 12)
                    if over || hold != nil {
                        ForEach([s.from, min(s.to, 24)], id: \.self) { x in
                            Capsule().fill(.white).frame(width: 4, height: 18).offset(x: w * x / 24 - 2)
                        }
                    }
                    if hold != nil {
                        Text("\(clock(s.from)) to \(clock(s.to))").num(11, .semibold).foregroundStyle(Ink.navy)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(.white, in: Capsule())
                            .fixedSize().position(x: min(max(w * (s.from + s.to) / 48, 45), w - 45), y: h / 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .onHover { over = $0; if !$0 { NSCursor.arrow.set() } }
            .onContinuousHover { phase in
                guard case .active(let p) = phase else { return }
                (grip(p.x, w) != nil ? NSCursor.resizeLeftRight : shift == nil ? .crosshair : .arrow).set()
            }
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { drag($0, w) }
                .onEnded { _ in drop() })
        }
        .frame(height: 26)
        .help(summary)
        .accessibilityHidden(true)
    }

    private func bar(_ from: Double, _ to: Double, _ w: CGFloat, _ h: CGFloat) -> some View {
        let a = min(max(from, 0), 24), b = min(max(to, a), 24)
        return Capsule().fill(color).frame(width: max(6, w * (b - a) / 24), height: h).offset(x: w * a / 24)
    }

    private func clock(_ h: Double) -> String {
        let m = Int((h * 60).rounded()) % (24 * 60)
        return String(format: "%02d:%02d", m / 60, m % 60)
    }
    private var summary: String {
        guard let span = draft.spanMinutes else { return "Drag to draw a shift" }
        return "\(Fmt.time(draft.start)) to \(Fmt.time(draft.end)), \(Fmt.hoursMinutes(span)) in all. Drag either end to change it."
    }

    private func grip(_ x: CGFloat, _ w: CGFloat) -> Hold? {
        guard let s = shift else { return nil }
        let a = abs(x - w * s.from / 24), b = abs(x - w * min(s.to, 24) / 24)
        guard min(a, b) < 9 else { return nil }
        return a < b ? .start : .end
    }

    private func drag(_ g: DragGesture.Value, _ w: CGFloat) {
        func hour(_ x: CGFloat) -> Double {
            let along = Double(x / w)
            return (min(max(along, 0), 1) * 96.0).rounded() / 4.0
        }
        if hold == nil {
            if let g = grip(g.startLocation.x, w) { hold = g }
            // Only a day with nothing on it: a stray drag must not replace hours.
            else if draft.start == nil, draft.end == nil, draft.workedMinutesOverride == nil, live == nil {
                hold = .new(hour(g.startLocation.x))
            }
        }
        guard let hold else { return }
        let x = hour(g.location.x)
        switch hold {
        case .new(let from): preview = (min(from, x), max(from, x))
        case .start: if let s = shift { preview = (min(x, s.to - 0.25), s.to) }
        case .end: if let s = shift { preview = (s.from, max(x, s.from + 0.25)) }
        }
    }

    private func drop() {
        defer { hold = nil; preview = nil }
        guard let p = preview, p.to - p.from >= 0.25, let hold else { return }
        let cal = Calendar.current
        // By wall clock, so a day the clocks change still reads as drawn.
        func time(_ h: Double) -> Date {
            let m = Int((h * 60).rounded()), day = cal.date(byAdding: .day, value: m / 1440, to: draft.date) ?? draft.date
            return cal.date(bySettingHour: (m % 1440) / 60, minute: m % 60, second: 0, of: day) ?? day
        }
        var next = draft
        if case .end = hold {} else { next.start = time(p.from) }
        if case .start = hold {} else { next.end = time(p.to) }
        draft = next
    }
}
