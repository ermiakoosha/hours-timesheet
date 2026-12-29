import Foundation
import SwiftUI

/// Owns the store, persists it, and is the only thing that mutates it.
///
/// Everything to do with hours is scoped by job. Methods that take no job work
/// on the selected one, which is what the tabs switch; the few that need a
/// particular job take it explicitly.
@MainActor
public final class StoreController: ObservableObject {

    @Published private(set) var store: Store { didSet { revision += 1 } }
    /// Goes up with every change, for anything worked out from the store.
    private(set) var revision = 0
    /// Ticks once a second while clocked in, to drive the live totals.
    /// Moves every second while a clock runs. Deliberately not published: only
    /// what is wrapped in `Live` follows it. Publishing it redrew the whole
    /// window, fourteen editable rows and all, once a second.
    private(set) var now: Date = Date() { didSet { ticker.now = now } }
    let ticker = Ticker()

    /// Set when History asks the period pane to jump to a particular period.
    @Published var focusPeriodStart: Date?
    /// What just happened to a moved day, with the way back. See DayMove.
    @Published var notice: MoveNotice?

    private let calendar = Calendar.current
    private var timer: Timer?
    private let fileURL: URL

    // MARK: Init

    public init(fileURL: URL? = nil) {
        let url = fileURL ?? StoreController.defaultFileURL()
        self.fileURL = url
        self.store = StoreController.load(from: url) ?? .makeDefault()
        // An upgraded or repaired store is written back at once, so the next
        // launch reads the new shape instead of redoing the upgrade and
        // handing every day a different job id.
        if store.needsImmediateSave {
            store.needsImmediateSave = false
            save()
        }
        startTickingIfNeeded()
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("Hours", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.json")
    }

    var storeLocation: URL { fileURL }

    // MARK: Persistence

    private static func load(from url: URL) -> Store? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Store.self, from: data)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(store) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Called after any change that leaves something unsent, so sync can react
    /// in a second or two rather than waiting for its timer.
    var onUnsentChange: (() -> Void)?

    func mutate(_ block: (inout Store) -> Void) {
        block(&store)
        save()
        if onUnsentChange != nil, hasUnsentChanges { onUnsentChange?() }
    }

    /// Every edit is written the moment it is made, so this is belt and braces
    /// for quit. Called from applicationWillTerminate.
    public func flush() { save() }

    // MARK: Jobs

    /// Every job, archived ones included, in display order.
    var allJobs: [Job] { store.jobs }

    /// The jobs the tabs show.
    var jobs: [Job] { store.jobs.filter { !$0.archived } }

    /// Never nil: the store guarantees at least one job and a selection that
    /// points at a real one.
    var job: Job {
        store.jobs.first { $0.id == store.selectedJobID }
            ?? store.jobs.first
            ?? Job(name: "My job", periodAnchor: Job.defaultAnchor())
    }

    var selectedJobID: UUID { job.id }

    /// The first tab.
    var primaryJobID: UUID { store.primaryJobID }

    func job(id: UUID) -> Job? { store.jobs.first { $0.id == id } }

    func select(jobID: UUID) {
        guard store.jobs.contains(where: { $0.id == jobID }), jobID != store.selectedJobID else { return }
        mutate { $0.selectedJobID = jobID }
    }

    @discardableResult
    func addJob(name: String) -> Job {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        var new = Job(name: trimmed.isEmpty ? "New job" : trimmed,
                      periodAnchor: Job.defaultAnchor(),
                      colorIndex: store.jobs.count,
                      sortIndex: (store.jobs.map(\.sortIndex).max() ?? 0) + 1,
                      updatedAt: Date(),
                      needsPush: true)
        // A second employer almost always means a second rate rather than a
        // second set of expenses, so a new job starts with no extras.
        new.extras = []
        mutate { $0.jobs.append(new); $0.selectedJobID = new.id }
        return new
    }

    func updateJob(_ id: UUID, _ block: (inout Job) -> Void) {
        guard let i = store.jobs.firstIndex(where: { $0.id == id }) else { return }
        var edited = store.jobs[i]
        block(&edited)
        // Writing the same job back would redraw the view that called this,
        // which would call it again. Compared on content only, so the sync
        // timestamp is never itself a reason to think something changed.
        guard !edited.contentEquals(store.jobs[i]) else { return }
        edited.updatedAt = Date()
        edited.needsPush = true
        mutate { $0.jobs[i] = edited }
    }

    /// Convenience for the common case: edit the job whose tab is open.
    func updateSelectedJob(_ block: (inout Job) -> Void) { updateJob(selectedJobID, block) }

    /// Hidden from the tabs, hours kept. The honest option for an employer you
    /// have stopped working for but whose periods you may still need.
    func setArchived(_ id: UUID, _ archived: Bool) {
        // Archiving everything would leave no tab to show.
        if archived && jobs.count <= 1 { return }
        updateJob(id) { $0.archived = archived }
        if archived && store.selectedJobID == id, let next = jobs.first {
            mutate { $0.selectedJobID = next.id }
        }
    }

    /// True only for a job that can be removed outright: not the last one, and
    /// carrying nothing that would be lost.
    func canDelete(_ id: UUID) -> Bool {
        store.jobs.count > 1
            && !store.days.contains { $0.jobID == id && $0.hasAnyData && !$0.isDeleted }
            && !store.activeClocks.contains { $0.jobID == id }
    }

    /// Only ever offered for an empty job — a job with hours is archived
    /// instead, because a local delete of days the server knows about would
    /// simply be pushed back by the next sync.
    func deleteJob(_ id: UUID) {
        guard canDelete(id) else { return }
        mutate { s in
            s.jobs.removeAll { $0.id == id }
            s.days.removeAll { $0.jobID == id }
            s.periods.removeAll { $0.jobID == id }
            if s.selectedJobID == id { s.selectedJobID = s.jobs.first?.id }
            s.deletedJobs.append(.init(jobID: id, at: Date()))
        }
    }

    func moveJob(_ id: UUID, to index: Int) {
        guard let from = store.jobs.firstIndex(where: { $0.id == id }) else { return }
        let to = max(0, min(index, store.jobs.count - 1))
        guard to != from else { return }
        mutate { s in
            let moved = s.jobs.remove(at: from)
            s.jobs.insert(moved, at: to)
            for i in s.jobs.indices {
                s.jobs[i].sortIndex = i
                s.jobs[i].needsPush = true
                s.jobs[i].updatedAt = Date()
            }
        }
    }

    // MARK: Settings

    var settings: Settings { store.settings }

    func updateSettings(_ block: (inout Settings) -> Void) {
        mutate {
            block(&$0.settings)
            $0.settings.updatedAt = Date()
            $0.settings.needsPush = true
        }
    }

    // MARK: Periods

    var currentPeriod: PayPeriod { currentPeriod(for: job) }

    func currentPeriod(for job: Job) -> PayPeriod {
        switch job.cycle {
        case .fortnight: return PayPeriod.containing(Date(), anchor: job.periodAnchor, calendar: calendar)
        case .contract:  return contractSpan(for: job)
        }
    }

    func period(containing date: Date) -> PayPeriod { period(containing: date, for: job) }

    func period(containing date: Date, for job: Job) -> PayPeriod {
        switch job.cycle {
        case .fortnight: return PayPeriod.containing(date, anchor: job.periodAnchor, calendar: calendar)
        // A contract has one span and every day is in it, so which date you
        // ask about makes no difference.
        case .contract:  return contractSpan(for: job)
        }
    }

    /// A contract's single span: its first recorded day through today. There
    /// are no periods to page through — the whole job is one total — so this
    /// has to stretch to cover every day that could carry hours, including a
    /// session running now and any day recorded ahead of today.
    func contractSpan(for job: Job) -> PayPeriod {
        let today = calendar.startOfDay(for: Date())
        var dates = store.days
            .filter { $0.jobID == job.id && !$0.isDeleted && $0.hasAnyData }
            .map { calendar.startOfDay(for: $0.date) }
        if let clock = clock(for: job.id) { dates.append(calendar.startOfDay(for: clock.startedAt)) }
        let first = min(dates.min() ?? today, today)
        let last = max(dates.max() ?? today, today)
        return PayPeriod(start: first, end: last)
    }

    /// Days of a period, in order, creating blank stand-ins for days with no
    /// entry so the list always shows the full fortnight.
    func days(in period: PayPeriod) -> [DayEntry] { days(in: period, for: job) }

    func days(in period: PayPeriod, for job: Job) -> [DayEntry] {
        switch job.cycle {
        case .fortnight:
            return period.dayDates(calendar: calendar).map { date in
                entry(for: date, jobID: job.id) ?? DayEntry(jobID: job.id, date: date)
            }

        case .contract:
            // A contract can run for months, so listing every date between the
            // first day and today would be a screen of blanks. Only the days
            // that carry something, plus today so there is always a row to
            // type into — newest first, because the one you want is the one
            // you are on.
            var dates = Set(store.days
                .filter { $0.jobID == job.id && !$0.isDeleted && $0.hasAnyData }
                .map { calendar.startOfDay(for: $0.date) })
            dates.insert(calendar.startOfDay(for: Date()))
            if let clock = clock(for: job.id) {
                dates.insert(calendar.startOfDay(for: clock.startedAt))
            }
            return dates.sorted(by: >).map { date in
                entry(for: date, jobID: job.id) ?? DayEntry(jobID: job.id, date: date)
            }
        }
    }

    /// Adds a day to a contract that would not otherwise be listed, so hours
    /// can be put against a date in the past without clocking anything.
    func addContractDay(_ date: Date, for job: Job) {
        let day = calendar.startOfDay(for: date)
        guard job.cycle == .contract, entry(for: day, jobID: job.id) == nil else { return }
        var fresh = DayEntry(jobID: job.id, date: day)
        fresh.extras = job.defaultExtras
        fresh.note = ""
        // Nothing worked yet, but a note-less blank would not survive `upsert`,
        // which treats an empty day as nothing to store. A zero override is
        // what makes the row real and editable.
        fresh.workedMinutesOverride = 0
        upsert(fresh)
    }

    /// Only the days that carry data, for exports and totals.
    func recordedDays(in period: PayPeriod) -> [DayEntry] { recordedDays(in: period, for: job) }

    /// Always chronological, whatever order the grid shows. Exports and
    /// totals read this, and a timesheet that ran backwards would be wrong.
    func recordedDays(in period: PayPeriod, for job: Job) -> [DayEntry] {
        days(in: period, for: job).filter { $0.hasAnyData }.sorted { $0.date < $1.date }
    }

    func summary(for period: PayPeriod) -> PeriodSummary { summary(for: period, job: job) }

    func summary(for period: PayPeriod, job: Job) -> PeriodSummary {
        PayMath.summary(days: recordedDays(in: period, for: job), job: job, calendar: calendar)
    }

    /// Every period of this job that has a recorded day or an export record,
    /// newest first, plus the current one so it is always reachable.
    func knownPeriods() -> [PayPeriod] { knownPeriods(for: job) }

    func knownPeriods(for job: Job) -> [PayPeriod] {
        // A contract has exactly one, by definition.
        if job.cycle == .contract { return [contractSpan(for: job)] }
        var starts = Set<Date>()
        for day in store.days where day.jobID == job.id && day.hasAnyData && !day.isDeleted {
            starts.insert(period(containing: day.date, for: job).start)
        }
        for record in store.periods where record.jobID == job.id {
            starts.insert(period(containing: record.startDate, for: job).start)
        }
        starts.insert(currentPeriod(for: job).start)
        return starts.sorted(by: >).map { PayPeriod.make(start: $0, calendar: calendar) }
    }

    func record(for period: PayPeriod) -> PeriodRecord? { record(for: period, jobID: selectedJobID) }

    func record(for period: PayPeriod, jobID: UUID) -> PeriodRecord? {
        store.periods.first {
            $0.jobID == jobID && calendar.isDate($0.startDate, inSameDayAs: period.start)
        }
    }

    func markExported(_ period: PayPeriod, folder: URL) {
        let jobID = selectedJobID
        mutate { s in
            if let i = s.periods.firstIndex(where: {
                $0.jobID == jobID && self.calendar.isDate($0.startDate, inSameDayAs: period.start)
            }) {
                s.periods[i].lastExportedAt = Date()
                s.periods[i].updatedAt = Date(); s.periods[i].needsPush = true
                s.periods[i].exportFolderPath = folder.path
            } else {
                s.periods.append(PeriodRecord(jobID: jobID, startDate: period.start,
                                              lastExportedAt: Date(),
                                              exportFolderPath: folder.path))
            }
        }
    }

    func setSent(_ period: PayPeriod, sent: Bool) {
        let jobID = selectedJobID
        mutate { s in
            if let i = s.periods.firstIndex(where: {
                $0.jobID == jobID && self.calendar.isDate($0.startDate, inSameDayAs: period.start)
            }) {
                s.periods[i].sentAt = sent ? Date() : nil
                s.periods[i].updatedAt = Date(); s.periods[i].needsPush = true
            } else if sent {
                s.periods.append(PeriodRecord(jobID: jobID, startDate: period.start, sentAt: Date()))
            }
        }
    }

    // MARK: Days

    /// A day as the app should see it. Tombstones read as absent.
    func entry(for date: Date) -> DayEntry? { entry(for: date, jobID: selectedJobID) }

    func entry(for date: Date, jobID: UUID) -> DayEntry? {
        guard let e = rawEntry(for: date, jobID: jobID), !e.isDeleted else { return nil }
        return e
    }

    /// Including tombstones. Only sync should need this.
    func rawEntry(for date: Date, jobID: UUID) -> DayEntry? {
        let day = calendar.startOfDay(for: date)
        return store.days.first {
            $0.jobID == jobID && calendar.isDate($0.date, inSameDayAs: day)
        }
    }

    /// Whether another job has hours on a date — the marker that tells you the
    /// day is not as empty as this tab makes it look.
    func otherJobsWorking(on date: Date, excluding jobID: UUID) -> [Job] {
        let day = calendar.startOfDay(for: date)
        return store.jobs.filter { other in
            other.id != jobID && store.days.contains {
                $0.jobID == other.id && !$0.isDeleted && $0.hasAnyData
                    && calendar.isDate($0.date, inSameDayAs: day)
            }
        }
    }

    func upsert(_ day: DayEntry) {
        var normalized = day
        if normalized.jobID == Job.unassigned { normalized.jobID = selectedJobID }
        normalized.date = calendar.startOfDay(for: day.date)
        // Publishing a change that changes nothing would redraw the views that
        // called this, which would call it again. Compared on content only, so
        // the sync timestamp is not itself a reason to think something changed.
        if let existing = rawEntry(for: normalized.date, jobID: normalized.jobID),
           existing.contentEquals(normalized) { return }
        normalized.updatedAt = Date()
        normalized.needsPush = true
        mutate { s in
            if let i = s.days.firstIndex(where: {
                $0.jobID == normalized.jobID && self.calendar.isDate($0.date, inSameDayAs: normalized.date)
            }) {
                s.days[i] = normalized
            } else {
                s.days.append(normalized)
            }
            s.days.sort { $0.date < $1.date }
        }
    }

    /// Clearing leaves a tombstone rather than removing the row, so the delete
    /// reaches your other devices instead of them pushing the day back.
    func clearDay(_ date: Date) { clearDay(date, jobID: selectedJobID) }

    func clearDay(_ date: Date, jobID: UUID) {
        let day = calendar.startOfDay(for: date)
        guard let existing = rawEntry(for: day, jobID: jobID), !existing.isDeleted else { return }
        let now = Date()
        var tomb = DayEntry(jobID: jobID, date: day)
        tomb.deletedAt = now
        tomb.updatedAt = now
        tomb.needsPush = true
        mutate { s in
            if let i = s.days.firstIndex(where: {
                $0.jobID == jobID && self.calendar.isDate($0.date, inSameDayAs: day)
            }) {
                s.days[i] = tomb
            }
        }
    }

    /// The extras marked "on by default" on this job, ready to attach to a day.
    func defaultExtras() -> [ExtraApplied] { job.defaultExtras }

    /// A fresh entry for a date, with default-on extras already applied.
    func newEntry(for date: Date) -> DayEntry {
        var day = DayEntry(jobID: selectedJobID, date: calendar.startOfDay(for: date))
        day.extras = defaultExtras()
        return day
    }

    // MARK: Arbitrary date ranges

    /// Recorded days of one job between two dates, both ends included.
    func recordedDays(from start: Date, through end: Date, jobID: UUID) -> [DayEntry] {
        let s = calendar.startOfDay(for: start)
        let e = calendar.startOfDay(for: end)
        return store.days.filter {
            $0.jobID == jobID && !$0.isDeleted && $0.hasAnyData && $0.date >= s && $0.date <= e
        }
    }

    /// Whether the running clock belongs to this job and falls in this range.
    private func clockFalls(in start: Date, through end: Date, jobID: UUID) -> Bool {
        guard let clock = clock(for: jobID) else { return false }
        let d = calendar.startOfDay(for: clock.startedAt)
        return d >= calendar.startOfDay(for: start) && d <= calendar.startOfDay(for: end)
    }

    /// Worked minutes over a range, including the clock running now.
    func liveWorkedMinutes(from start: Date, through end: Date, jobID: UUID) -> Int {
        var minutes = recordedDays(from: start, through: end, jobID: jobID)
            .reduce(0) { $0 + $1.workedMinutes }
        if clockFalls(in: start, through: end, jobID: jobID) { minutes += runningMinutes(for: jobID) }
        return minutes
    }

    /// Pay over a range, extras included, plus what the running clock has added.
    func liveTotal(from start: Date, through end: Date, job: Job) -> Decimal {
        var total = PayMath.summary(days: recordedDays(from: start, through: end, jobID: job.id),
                                    job: job, calendar: calendar).total
        if let clock = clock(for: job.id), clockFalls(in: start, through: end, jobID: job.id) {
            total += liveBasePayDelta(clock: clock, job: job)
        }
        return PayMath.round(total, places: 2)
    }

    // MARK: Menu bar

    /// The text beside the menu bar icon, or nil for icon only. Reads the job
    /// whose tab is open, except for a running session, which always reports
    /// the job it is actually running for.
    public func menuBarText(now reference: Date = Date()) -> String? {
        let shown = job
        let today = calendar.startOfDay(for: reference)
        let week = WeekRange.containing(reference, calendar: calendar)
        let period = self.period(containing: reference, for: shown)

        switch store.settings.menuBarStat {
        case .none:
            return nil
        case .session:
            guard isClockedIn else { return nil }
            return Fmt.hoursMinutes(runningSeconds / 60)
        case .todayHours:
            return Fmt.hoursMinutes(liveWorkedMinutes(from: today, through: today, jobID: shown.id))
        case .todayEarnings:
            return Fmt.money(liveTotal(from: today, through: today, job: shown), code: shown.currencyCode)
        case .weekHours:
            return Fmt.hoursMinutes(liveWorkedMinutes(from: week.start, through: week.end, jobID: shown.id))
        case .weekEarnings:
            return Fmt.money(liveTotal(from: week.start, through: week.end, job: shown), code: shown.currencyCode)
        case .periodHours:
            return Fmt.hoursMinutes(liveWorkedMinutes(from: period.start, through: period.end, jobID: shown.id))
        case .periodEarnings:
            return Fmt.money(liveTotal(from: period.start, through: period.end, job: shown), code: shown.currencyCode)
        }
    }

    /// A number alone does not say what it counts, and with more than one
    /// employer it does not say whose, so the tooltip gives both.
    public func menuBarTooltip() -> String {
        let stat = store.settings.menuBarStat.label.lowercased()
        guard store.jobs.count > 1 else { return "Hours — \(stat)" }
        let running = runningClocks.compactMap { job(id: $0.jobID)?.name }
        if !running.isEmpty {
            return "Hours — \(stat), on the clock for \(running.joined(separator: " and "))"
        }
        return "Hours — \(job.name), \(stat)"
    }

    /// One line describing a day, for the --demo-clock diagnostic.
    public func describeDay(_ date: Date) -> String {
        guard let e = entry(for: date) else { return "no entry stored" }
        return "worked=\(e.workedMinutes)m span=\(e.spanMinutes.map(String.init) ?? "-")m "
            + "start=\(Fmt.time(e.start)) end=\(Fmt.time(e.end))"
    }

    // MARK: Clock
    //
    // One running session per employer, and they are independent — you can be
    // on the clock for two at once. Every method here takes the job it acts
    // on, defaulting to whichever tab is open.

    /// Every session running right now, in the order the jobs are tabbed.
    var runningClocks: [ActiveClock] {
        store.jobs.compactMap { job in store.activeClocks.first { $0.jobID == job.id } }
    }

    func clock(for jobID: UUID) -> ActiveClock? {
        store.activeClocks.first { $0.jobID == jobID }
    }

    /// The session for the tab that is open, if it has one.
    var activeClock: ActiveClock? { clock(for: selectedJobID) }

    /// Whether the tab that is open has a session running.
    public var isClockedIn: Bool { activeClock != nil }

    /// Kept for the places that only need to know "is anything running".
    var isClockedInHere: Bool { isClockedIn }

    var isClockedInAnywhere: Bool { !store.activeClocks.isEmpty }

    /// The sessions running for employers other than the one on screen.
    func otherRunningClocks() -> [(job: Job, clock: ActiveClock)] {
        runningClocks.compactMap { clock in
            guard clock.jobID != selectedJobID, let j = job(id: clock.jobID) else { return nil }
            return (j, clock)
        }
    }

    var clockedInJob: Job? { activeClock.flatMap { job(id: $0.jobID) } }

    /// Sessions that have been running long enough to be a forgotten clock-out
    /// rather than a shift. Worth saying out loud: left alone, one of these
    /// quietly adds tens of hours to a period total.
    func forgottenSessions() -> [(job: Job, clock: ActiveClock)] {
        runningClocks.compactMap { clock in
            guard SessionSplit.looksForgotten(start: clock.startedAt, now: now, calendar: calendar),
                  let j = job(id: clock.jobID) else { return nil }
            return (j, clock)
        }
    }

    public var isPaused: Bool { activeClock?.isPaused ?? false }

    /// Worked time on this tab's session — what gets paid, pauses removed.
    public var runningSeconds: Int { runningSeconds(for: selectedJobID) }
    public func runningSeconds(for jobID: UUID) -> Int {
        clock(for: jobID)?.workedSeconds(at: now) ?? 0
    }

    /// Clock in to now, pauses included.
    public var runningElapsedSeconds: Int {
        activeClock?.elapsedSeconds(at: now) ?? 0
    }

    public var runningPausedSeconds: Int {
        activeClock?.pausedSeconds(at: now) ?? 0
    }

    var runningMinutes: Int { runningSeconds / 60 }
    func runningMinutes(for jobID: UUID) -> Int { runningSeconds(for: jobID) / 60 }

    /// Marks one employer's session as something the server has to hear about:
    /// the session itself while it runs, or the fact that it ended.
    private func noteClockChange(_ jobID: UUID, in s: inout Store) {
        s.stoppedClocks.removeAll { $0.jobID == jobID }
        if let i = s.activeClocks.firstIndex(where: { $0.jobID == jobID }) {
            s.activeClocks[i].updatedAt = Date()
            s.activeClocks[i].needsPush = true
        } else {
            s.stoppedClocks.append(.init(jobID: jobID, at: Date()))
        }
    }

    /// `at` exists so the clock can be driven from the checks; the app always
    /// uses the default. Starting one employer's session leaves every other
    /// employer's running untouched.
    public func clockIn(at startedAt: Date = Date()) { clockIn(jobID: selectedJobID, at: startedAt) }

    public func clockIn(jobID: UUID, at startedAt: Date = Date()) {
        guard clock(for: jobID) == nil else { return }
        mutate {
            $0.activeClocks.append(ActiveClock(jobID: jobID, startedAt: startedAt))
            noteClockChange(jobID, in: &$0)
        }
        startTickingIfNeeded()
    }

    /// Writes the finished session into its job's entry for that day. If the
    /// day already has worked time — a shift with a break in the middle — the
    /// session is added to it and the total becomes an explicit override, which
    /// is exactly the "4:00 to 9:00 but only 3 hours" case.
    public func clockOut(at endedAt: Date = Date()) { clockOut(jobID: selectedJobID, at: endedAt) }

    public func clockOut(jobID: UUID, at endedAt: Date = Date()) {
        guard let clock = clock(for: jobID) else { return }

        // The worked figure takes the pauses out, because that is what is
        // paid. The span each day keeps is worked out per piece below, since a
        // session that crossed midnight has a different one on each side.
        let workedMinutes = Int((Double(clock.workedSeconds(at: endedAt)) / 60.0).rounded())

        // A session that ran past midnight is shared out across the days it
        // actually covered. Putting all of it on the day it started is how a
        // single Thursday ends up holding thirty-six hours.
        let pieces = SessionSplit.segments(start: clock.startedAt, end: endedAt,
                                           workedMinutes: workedMinutes, calendar: calendar)

        for piece in pieces where piece.workedMinutes > 0 || pieces.count == 1 {
            var day = entry(for: piece.day, jobID: jobID)
                ?? DayEntry(jobID: jobID, date: piece.day,
                            extras: job(id: jobID)?.defaultExtras ?? [])
            let pieceSpan = Int((piece.end.timeIntervalSince(piece.start) / 60).rounded())

            if day.isWorked {
                // A second session on a day that already has one: keep the
                // first clock-in and the last clock-out, and add up the worked
                // time. Weekend work moved here can sit later than this one.
                let combined = day.workedMinutes + piece.workedMinutes
                day.start = min(day.start ?? piece.start, piece.start)
                day.end = max(day.end ?? piece.end, piece.end)
                day.workedMinutesOverride = combined
            } else {
                day.start = piece.start
                day.end = piece.end
                // Only pin the worked figure when it disagrees with the span,
                // so a session with no pauses is not marked as hand-adjusted.
                day.workedMinutesOverride =
                    (piece.workedMinutes == pieceSpan && pieces.count == 1) ? nil : piece.workedMinutes
            }
            upsert(day)
        }

        mutate {
            $0.activeClocks.removeAll { $0.jobID == jobID }
            noteClockChange(jobID, in: &$0)
        }
        stopTickingIfIdle()
    }

    // MARK: Pausing

    /// Edits one employer's running session in place.
    private func editClock(_ jobID: UUID, _ block: (inout ActiveClock) -> Void) {
        guard let i = store.activeClocks.firstIndex(where: { $0.jobID == jobID }) else { return }
        mutate {
            block(&$0.activeClocks[i])
            noteClockChange(jobID, in: &$0)
        }
    }

    func pauseClock(at date: Date = Date()) { pauseClock(jobID: selectedJobID, at: date) }
    func pauseClock(jobID: UUID, at date: Date = Date()) {
        guard let c = clock(for: jobID), !c.isPaused else { return }
        editClock(jobID) { $0.pausedSince = date }
    }

    func resumeClock(at date: Date = Date()) { resumeClock(jobID: selectedJobID, at: date) }
    func resumeClock(jobID: UUID, at date: Date = Date()) {
        guard let c = clock(for: jobID), let since = c.pausedSince else { return }
        editClock(jobID) {
            $0.bankedPauseSeconds += max(0, Int(date.timeIntervalSince(since)))
            $0.pausedSince = nil
        }
    }

    public func togglePause(at date: Date = Date()) { togglePause(jobID: selectedJobID, at: date) }
    public func togglePause(jobID: UUID, at date: Date = Date()) {
        if clock(for: jobID)?.isPaused == true { resumeClock(jobID: jobID, at: date) }
        else { pauseClock(jobID: jobID, at: date) }
    }

    /// Sets the worked time on a running session outright, rather than making
    /// you work backwards to a clock-in time. The start moves to whatever makes
    /// the figure true; pauses are kept, so the span still includes them.
    public func setRunningWorked(minutes: Int, now reference: Date = Date()) {
        setRunningWorked(jobID: selectedJobID, minutes: minutes, now: reference)
    }

    public func setRunningWorked(jobID: UUID, minutes: Int, now reference: Date = Date()) {
        guard let c = clock(for: jobID) else { return }
        let target = max(0, minutes) * 60
        let paused = c.pausedSeconds(at: reference)
        editClock(jobID) {
            $0.startedAt = reference.addingTimeInterval(-Double(target + paused))
        }
    }

    /// Corrects the clock-in time of a running session. A start in the future
    /// is pulled back to now, and one that would make the pauses longer than
    /// the session is refused.
    func setClockStart(_ newStart: Date, now reference: Date = Date()) {
        setClockStart(newStart, jobID: selectedJobID, now: reference)
    }

    func setClockStart(_ newStart: Date, jobID: UUID, now reference: Date = Date()) {
        guard let c = clock(for: jobID) else { return }
        let clamped = min(newStart, reference)
        let elapsed = max(0, Int(reference.timeIntervalSince(clamped)))
        guard elapsed >= c.pausedSeconds(at: reference) else { return }
        editClock(jobID) { $0.startedAt = clamped }
    }

    func cancelClock() { cancelClock(jobID: selectedJobID) }
    func cancelClock(jobID: UUID) {
        guard clock(for: jobID) != nil else { return }
        mutate {
            $0.activeClocks.removeAll { $0.jobID == jobID }
            noteClockChange(jobID, in: &$0)
        }
        stopTickingIfIdle()
    }

    // MARK: Live figures

    /// Period total including time accruing on that employer's running clock,
    /// so the number on screen is what has actually been earned right now. A
    /// session running for a different employer adds nothing here.
    func liveTotal(for period: PayPeriod) -> Decimal { liveTotal(for: period, job: job) }

    func liveTotal(for period: PayPeriod, job: Job) -> Decimal {
        var total = summary(for: period, job: job).total
        guard let clock = clock(for: job.id),
              period.contains(clock.startedAt, calendar: calendar) else { return total }
        total += liveBasePayDelta(clock: clock, job: job)
        return PayMath.round(total, places: 2)
    }

    func liveWorkedMinutes(for period: PayPeriod) -> Int { liveWorkedMinutes(for: period, job: job) }

    func liveWorkedMinutes(for period: PayPeriod, job: Job) -> Int {
        var minutes = summary(for: period, job: job).workedMinutes
        if let clock = clock(for: job.id),
           period.contains(clock.startedAt, calendar: calendar) {
            minutes += runningMinutes(for: job.id)
        }
        return minutes
    }

    /// Worked minutes for one day, including that job's clock running on it.
    func liveWorkedMinutes(for day: DayEntry) -> Int {
        var minutes = day.workedMinutes
        if let clock = clock(for: day.jobID),
           calendar.isDate(clock.startedAt, inSameDayAs: day.date) {
            minutes += runningMinutes(for: day.jobID)
        }
        return minutes
    }

    func liveDayTotal(for day: DayEntry) -> Decimal {
        guard let dayJob = job(id: day.jobID) ?? store.jobs.first else { return 0 }
        var total = PayMath.dayTotal(for: day, job: dayJob, calendar: calendar)
        if let clock = clock(for: day.jobID),
           calendar.isDate(clock.startedAt, inSameDayAs: day.date) {
            total += liveBasePayDelta(clock: clock, job: dayJob)
        }
        return PayMath.round(total, places: 2)
    }

    /// What a running session has added so far, under its job's pay type.
    private func liveBasePayDelta(clock: ActiveClock, job: Job) -> Decimal {
        let dayDate = calendar.startOfDay(for: clock.startedAt)
        let existing = entry(for: dayDate, jobID: job.id) ?? DayEntry(jobID: job.id, date: dayDate)
        let minutes = runningMinutes(for: job.id)

        switch job.payType {
        case .hourly:
            return job.rate * Decimal(minutes) / 60
        case .daily, .monthly:
            // A part-worked day already counts as a whole unit, so a running
            // clock only adds anything if the day had nothing on it yet.
            guard !existing.isWorked, minutes > 0 else { return 0 }
            var provisional = existing
            provisional.workedMinutesOverride = minutes
            return PayMath.basePay(for: provisional, job: job, calendar: calendar)
        }
    }

    // MARK: Ticking

    func startTickingIfNeeded() {
        guard !store.activeClocks.isEmpty, timer == nil else { return }
        now = Date()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Pay and totals are worked out in whole minutes, so the window as a whole
    /// only has something new to show when one of those turns over.
    func tick(at date: Date = Date()) {
        let before = tickShape
        now = date
        if tickShape != before { objectWillChange.send() }
    }

    private var tickShape: [Int] {
        [Int(calendar.startOfDay(for: now).timeIntervalSince1970), forgottenSessions().count]
            + runningClocks.map { $0.workedSeconds(at: now) / 60 }
    }

    /// Only stops once every employer's session has ended — one of two
    /// running clocks finishing must not freeze the other.
    func stopTickingIfIdle() {
        guard store.activeClocks.isEmpty else { now = Date(); objectWillChange.send(); return }
        stopTicking()
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
        now = Date()
        objectWillChange.send()
    }
}

/// The seconds hand. See `Live`.
@MainActor
final class Ticker: ObservableObject {
    @Published fileprivate(set) var now = Date()
}
