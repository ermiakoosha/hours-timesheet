import Foundation

/// Splitting a finished session across the calendar days it actually covered.
///
/// A session that runs past midnight used to land entirely on the day it
/// started, which is how a single Thursday ends up holding thirty-six hours.
/// A day cannot hold more than twenty-four, and a timesheet that says it does
/// is one nobody will pay.
enum SessionSplit {

    struct Segment: Hashable {
        /// Start of the calendar day this piece belongs to.
        let day: Date
        let start: Date
        let end: Date
        /// The worked share of this piece, pauses already removed.
        let workedMinutes: Int
    }

    /// Cuts the span at each midnight it crosses and shares the worked time
    /// out in proportion to how much of the session fell on each day.
    ///
    /// Pauses cannot be attributed to a particular day — the clock only
    /// records how long they lasted in total — so they are spread evenly
    /// rather than guessed at. For a session inside one day, which is nearly
    /// all of them, this returns exactly what it was given.
    static func segments(start: Date, end: Date, workedMinutes: Int,
                         calendar: Calendar = .current) -> [Segment] {
        guard end > start else {
            return [Segment(day: calendar.startOfDay(for: start),
                            start: start, end: end, workedMinutes: max(0, workedMinutes))]
        }

        // Cut points: the start, every midnight strictly inside the span, the end.
        var bounds: [Date] = [start]
        var midnight = calendar.startOfDay(for: start)
        while let next = calendar.date(byAdding: .day, value: 1, to: midnight), next < end {
            if next > start { bounds.append(next) }
            midnight = next
        }
        bounds.append(end)

        let total = end.timeIntervalSince(start)
        var out: [Segment] = []
        var assigned = 0

        for i in 0..<(bounds.count - 1) {
            let from = bounds[i], to = bounds[i + 1]
            let share = to.timeIntervalSince(from) / total
            // The last piece takes whatever rounding left over, so the parts
            // always add back up to the whole.
            let minutes = i == bounds.count - 2
                ? max(0, workedMinutes - assigned)
                : Int((Double(workedMinutes) * share).rounded())
            assigned += minutes
            out.append(Segment(day: calendar.startOfDay(for: from),
                               start: from, end: to, workedMinutes: minutes))
        }
        return out
    }

    /// How long a session may run before it is far more likely to be a
    /// forgotten clock-out than a real shift. Nobody works sixteen hours
    /// straight without noticing; plenty of people leave a clock running
    /// overnight.
    static let suspectAfterHours = 16

    static func looksForgotten(start: Date, now: Date, calendar: Calendar = .current) -> Bool {
        let hours = now.timeIntervalSince(start) / 3600
        if hours >= Double(suspectAfterHours) { return true }
        // Crossing a date boundary is the other tell, even on a short span.
        return !calendar.isDate(start, inSameDayAs: now)
    }
}

/// The rules for the "done" box beside a running clock — the one that sets the
/// session's worked time outright.
enum DurationField {

    /// Whether leaving the box should write anything at all.
    ///
    /// It must not. The box stops following the clock while the cursor is in
    /// it, so a value typed there is never overwritten mid-keystroke. The cost
    /// is that the text goes stale: leave the cursor in it for half an hour and
    /// it still reads what it read when you clicked. Writing that back on the
    /// way out sets the session to a figure from half an hour ago — and when
    /// the box was showing 0:00, because the session had only just begun, it
    /// sets it to nothing and the elapsed time is gone.
    ///
    /// So only a figure the person actually changed is written.
    static func shouldCommit(text: String, baseline: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces) != baseline.trimmingCharacters(in: .whitespaces)
    }

    /// Why a parsed figure cannot be used, or nil if it can. One session
    /// cannot be longer than a day; a figure that says it is almost always
    /// means minutes typed into an hours box.
    static func problem(minutes: Int) -> String? {
        guard minutes > 24 * 60 else { return nil }
        return "That is \(Fmt.hoursMinutes(minutes)). For \(minutes) minutes type \(minutes)m."
    }
}
