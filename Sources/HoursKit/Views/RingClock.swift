import SwiftUI

/// The Clock page's ring, small enough to sit in the corner of the timesheet:
/// the same thin figures, with today's work around them.
struct RingClock: View {
    @EnvironmentObject var c: StoreController
    static let size: CGFloat = 134
    let open: () -> Void
    @State private var over = false

    var body: some View {
        let entry = c.entry(for: Date()) ?? DayEntry(jobID: c.job.id, date: Calendar.current.startOfDay(for: Date()))
        Button(action: open) {
            ZStack {
                TimelineView(.everyMinute) { tick in Ring(marks: c.coilMarks(back: 0).filter { $0.day == 0 }, hour: SkyTone.hour(tick.date)) }
                Group {
                    if c.isClockedIn {
                        Live(ticker: c.ticker) {
                            face(Fmt.stopwatch(c.runningSeconds), small: 2, dimmed: c.isPaused,
                                 note: c.isPaused ? "Paused" : c.job.payType == .hourly
                                    ? Fmt.money(PayMath.round(c.job.rate * Decimal(c.runningMinutes) / 60, places: 2), code: c.job.currencyCode)
                                    : "On the clock")
                        }
                    } else {
                        face(Fmt.hoursMinutes(entry.workedMinutes), small: 0, dimmed: false, note: "today")
                    }
                }
            }
            .frame(width: Self.size, height: Self.size)
            .contentShape(Circle())
            .scaleEffect(over ? 1.02 : 1)
            .animation(.easeOut(duration: 0.16), value: over)
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .foregroundStyle(.white)
        .help("Open the clock, where you can change the time")
        .accessibilityLabel("\(c.job.name), \(Fmt.hoursMinutes(c.isClockedIn ? c.runningSeconds / 60 : entry.workedMinutes))\(c.isPaused ? ", paused" : ""). Open the clock")
    }

    private func face(_ text: String, small: Int, dimmed: Bool, note: String) -> some View {
        VStack(spacing: 5) {
            Digits(text: text, small: small, dimmed: dimmed).frame(maxWidth: 84).frame(height: 30)
            Text(note).num(12, .semibold).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 80)
        }
        .padding(.top, 8)
    }
}

/// A day once round, noon at the top, like the big one.
private struct Ring: View {
    let marks: [CoilMark]
    let hour: Double

    var body: some View {
        Canvas { g, size in
            let mid = CGPoint(x: size.width / 2, y: size.height / 2), r = size.width / 2 - 12
            func angle(_ h: Double) -> Angle { .degrees((h - 12) * 15 - 90) }
            func round(_ inset: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: mid.x - r + inset, y: mid.y - r + inset, width: (r - inset) * 2, height: (r - inset) * 2))
            }
            g.fill(round(0), with: .color(Ink.well))
            g.stroke(round(0), with: .color(.white.opacity(0.5)), lineWidth: 1.5)
            for h in [0.0, 12] {
                let a = angle(h).radians
                var tick = Path()
                tick.move(to: CGPoint(x: mid.x + cos(a) * (r - 3), y: mid.y + sin(a) * (r - 3)))
                tick.addLine(to: CGPoint(x: mid.x + cos(a) * (r - 6), y: mid.y + sin(a) * (r - 6)))
                g.stroke(tick, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            for m in marks {
                var arc = Path()
                // A second employer at the same hour rides just outside the first.
                arc.addArc(center: mid, radius: r + CGFloat(min(m.lane, 1)) * 7, startAngle: angle(m.from),
                           endAngle: angle(min(24, max(m.to, m.from + 0.25))), clockwise: false)
                var glow = g
                glow.addFilter(.shadow(color: m.color.opacity(0.9), radius: m.live ? 6 : 4))
                glow.stroke(arc, with: .color(m.color), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                g.stroke(arc, with: .color(.white.opacity(m.live ? 0.5 : 0.3)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
            let a = angle(hour).radians, at = CGPoint(x: mid.x + cos(a) * r, y: mid.y + sin(a) * r)
            var now = g
            now.addFilter(.shadow(color: .white.opacity(0.9), radius: 5))
            now.fill(Path(ellipseIn: CGRect(x: at.x - 4.5, y: at.y - 4.5, width: 9, height: 9)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}
