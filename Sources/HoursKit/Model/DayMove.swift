import Foundation

/// What the strip along the bottom says after a day was moved.
struct MoveNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    /// The days as they were. Empty when nothing was moved.
    var before: [DayEntry] = []
    /// Hours found under another employer that one press can bring over.
    var offer: Offer?
    struct Offer { let date: Date; let from: UUID; let to: UUID; let label: String }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Weekend work that should be billed on the Monday after it.
extension StoreController {
    /// The Monday a weekend day can be counted on. Nil on a weekday.
    static func mondayAfter(_ date: Date, calendar: Calendar = .current) -> Date? {
        let day = calendar.startOfDay(for: date), n = calendar.component(.weekday, from: day)
        guard n == 1 || n == 7 else { return nil }
        return calendar.date(byAdding: .day, value: n == 1 ? 1 : 2, to: day)
    }

    /// "Sun, Dec 27", written the same way on the site.
    static func dayName(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday(.abbreviated).month(.abbreviated).day()) }

    /// Moves a weekend day's hours, times, extras and note to its Monday. Work
    /// already there is added to, never replaced. The note keeps the day it was
    /// really worked, so the timesheet stays true.
    @discardableResult
    func countOnMonday(_ date: Date, jobID: UUID, from source: UUID? = nil) -> Bool {
        let cal = Calendar.current, source = source ?? jobID
        guard let job = job(id: jobID), let from = entry(for: date, jobID: source), from.isWorked,
              let monday = Self.mondayAfter(date) else { return false }
        let old = entry(for: monday, jobID: jobID), minutes = from.workedMinutes
        var to = old ?? DayEntry(jobID: jobID, date: monday)
        let name = Self.dayName(monday)

        // Paid by the day, two days on one date would be paid as one.
        if to.isWorked, job.payType != .hourly {
            notice = MoveNotice(text: "\(name) already has work. \(job.name) isn't paid by the hour, so moving this would lose a day's pay.")
            return false
        }
        guard to.workedMinutes + minutes <= 24 * 60 else {
            notice = MoveNotice(text: "That would put more than 24 hours on \(name).")
            return false
        }

        let gap = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: monday).day ?? 0
        func shift(_ d: Date?) -> Date? { d.flatMap { cal.date(byAdding: .day, value: gap, to: $0) } }
        let starts = [to.start, shift(from.start)].compactMap { $0 }, ends = [to.end, shift(from.end)].compactMap { $0 }
        if to.isWorked {
            to.workedMinutesOverride = to.workedMinutes + minutes
            to.start = starts.min(); to.end = ends.max()
        } else {
            to.start = shift(from.start); to.end = shift(from.end)
            to.workedMinutesOverride = from.workedMinutesOverride
            // A clock change between the two days must not change the pay.
            if to.workedMinutes != minutes { to.workedMinutesOverride = minutes }
        }
        // Another employer has its own extras. One with the same name comes
        // along; any other stays on the day, where it can still be seen.
        var left = DayEntry(jobID: source, date: from.date)
        for var extra in from.extras {
            if source != jobID {
                guard let same = job.extras.first(where: { $0.name.lowercased() == extra.name.lowercased() }) else { left.extras.append(extra); continue }
                extra.definitionID = same.id
            }
            if let i = to.extras.firstIndex(where: { $0.definitionID == extra.definitionID }) { to.extras[i].amount += extra.amount }
            else { to.extras.append(extra) }
        }
        to.note = [to.note, from.note, "\(Fmt.hoursMinutes(minutes)) worked \(Self.dayName(date))"]
            .filter { !$0.isEmpty }.joined(separator: "; ")

        put([left, to])
        let next = job.cycle == .fortnight && !period(containing: date, for: job).contains(monday)
        notice = MoveNotice(text: "\(Fmt.hoursMinutes(minutes)) now counts on \(name)\(source == jobID ? "" : " for \(job.name)")\(next ? ", in your next period" : "").",
                            before: [from, old ?? DayEntry(jobID: jobID, date: monday)])
        return true
    }

    /// Why a weekend day has nothing to move, and where its hours are.
    func explainNoMove(_ date: Date, jobID: UUID) {
        let name = Self.dayName(date), mine = job(id: jobID)?.name ?? "this employer"
        if let running = clock(for: jobID), Calendar.current.isDate(running.startedAt, inSameDayAs: date) {
            notice = MoveNotice(text: "\(mine) is still on the clock. Clock out first, or press Clock out onto Monday on the Clock page.")
        } else if let other = otherJobsWorking(on: date, excluding: jobID).first, let day = entry(for: date, jobID: other.id), day.isWorked {
            notice = MoveNotice(text: "\(mine) has no hours on \(name). That day's \(Fmt.hoursMinutes(day.workedMinutes)) is under \(other.name).",
                                offer: .init(date: date, from: other.id, to: jobID, label: "Move it to \(mine), Monday"))
        } else {
            notice = MoveNotice(text: "\(mine) has no hours on \(name) yet.")
        }
    }

    /// The Monday a running session can be counted on: it began, or is still
    /// going, on a weekend.
    func mondayForRunning(_ jobID: UUID, at end: Date = Date()) -> Date? {
        guard let clock = clock(for: jobID) else { return nil }
        return Self.mondayAfter(clock.startedAt) ?? Self.mondayAfter(end)
    }

    /// Clocks out and counts the weekend part on Monday, in one press. Undo
    /// leaves the hours on the day they were worked, never loses them.
    func clockOutToMonday(jobID: UUID, at end: Date = Date()) {
        guard let start = clock(for: jobID)?.startedAt else { return }
        clockOut(jobID: jobID, at: end)
        let cal = Calendar.current
        var day = cal.startOfDay(for: start), before: [DayEntry] = []
        while day <= end {
            if Self.mondayAfter(day) != nil, countOnMonday(day, jobID: jobID), let n = notice {
                // Saturday and Sunday share a Monday: keep it as it was first.
                before += n.before.filter { b in !before.contains { cal.isDate($0.date, inSameDayAs: b.date) } }
                notice = MoveNotice(text: n.text, before: before)
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
    }

    func takeOffer() {
        guard let o = notice?.offer else { return }
        countOnMonday(o.date, jobID: o.to, from: o.from)
    }

    func undoMove() {
        guard let n = notice, !n.before.isEmpty else { return }
        put(n.before)
        notice = nil
    }

    /// Several days as one change, so a half-made move is never saved. An empty
    /// day is written as a deletion, which is what reaches the other devices.
    private func put(_ days: [DayEntry]) {
        let now = Date()
        mutate { s in
            for var d in days {
                d.date = Calendar.current.startOfDay(for: d.date)
                d.deletedAt = d.hasAnyData ? nil : now
                d.updatedAt = now
                d.needsPush = true
                if let i = s.days.firstIndex(where: { $0.jobID == d.jobID && Calendar.current.isDate($0.date, inSameDayAs: d.date) }) { s.days[i] = d }
                else if d.hasAnyData { s.days.append(d) }
            }
            s.days.sort { $0.date < $1.date }
        }
    }
}
