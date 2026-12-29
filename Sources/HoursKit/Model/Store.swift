import Foundation

// MARK: - Pay type

enum PayType: String, Codable, CaseIterable, Identifiable {
    case hourly, daily, monthly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hourly: return "Hourly"
        case .daily: return "Daily"
        case .monthly: return "Monthly"
        }
    }

    /// The thing the rate is multiplied by.
    var unitNoun: String {
        switch self {
        case .hourly: return "hour"
        case .daily: return "day"
        case .monthly: return "month"
        }
    }

    var ratePerLabel: String { "per \(unitNoun)" }
}

// MARK: - Extras

/// A kind of per-day add-on the user defines once, e.g. "Transit" at $10.
struct ExtraDefinition: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var defaultAmount: Decimal
    var onByDefault: Bool = false
}

/// An extra as actually applied to one day. The amount is copied in, not
/// referenced, so changing the definition later never rewrites past periods.
struct ExtraApplied: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var definitionID: UUID
    var name: String
    var amount: Decimal
}

// MARK: - Day

struct DayEntry: Codable, Identifiable, Hashable {
    /// Which employer this day's hours belong to. Two jobs can both have hours
    /// on the same date; those are two separate rows.
    var jobID: UUID = Job.unassigned
    /// Start of day, local time.
    var date: Date

    /// The job and the date together *are* the identity. This must not be a
    /// fresh UUID: the day list builds blank stand-ins for days with no entry
    /// on every redraw, and a new id each time makes SwiftUI discard and
    /// rebuild every row, which each rebuild then writes to the store — an
    /// endless redraw loop.
    var id: DayKey { DayKey(jobID: jobID, date: date) }
    var start: Date?
    var end: Date?
    /// Set when the worked time differs from end - start, e.g. a long break.
    var workedMinutesOverride: Int?
    var extras: [ExtraApplied] = []
    var note: String = ""

    /// When this day last changed. Sync compares these to decide which copy of
    /// a day wins, so it moves on every real edit and never otherwise.
    var updatedAt: Date = .distantPast
    /// A deleted day is kept as a tombstone rather than removed. A row that
    /// simply vanishes cannot propagate — the other device never hears about
    /// it and pushes its own copy straight back.
    var deletedAt: Date?

    var isDeleted: Bool { deletedAt != nil }

    /// Set when this device changes the day, cleared once the server has it.
    ///
    /// Sync must not decide "did I edit this?" by comparing a clock on this
    /// machine with a clock on the server. They are never exactly in step, and
    /// when the local one is behind, a real edit looks older than the copy it
    /// was made from — so it is never sent, and is then overwritten by it.
    var needsPush: Bool = false

    // Decoded key by key so a store written before syncing existed still
    // loads. The file is read with `try?`, so one missing key would throw and
    // take every recorded day with it.
    enum CodingKeys: String, CodingKey {
        case jobID, date, start, end, workedMinutesOverride, extras, note
        case updatedAt, deletedAt, needsPush
    }

    init(jobID: UUID = Job.unassigned, date: Date, start: Date? = nil, end: Date? = nil,
         workedMinutesOverride: Int? = nil, extras: [ExtraApplied] = [],
         note: String = "", updatedAt: Date = .distantPast, deletedAt: Date? = nil,
         needsPush: Bool = false) {
        self.jobID = jobID
        self.date = date
        self.start = start
        self.end = end
        self.workedMinutesOverride = workedMinutesOverride
        self.extras = extras
        self.note = note
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.needsPush = needsPush
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Absent in any store written before jobs existed; the migration in
        // Store swaps the sentinel for the first real job's id.
        jobID = try c.decodeIfPresent(UUID.self, forKey: .jobID) ?? Job.unassigned
        date = try c.decode(Date.self, forKey: .date)
        start = try c.decodeIfPresent(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        workedMinutesOverride = try c.decodeIfPresent(Int.self, forKey: .workedMinutesOverride)
        extras = try c.decodeIfPresent([ExtraApplied].self, forKey: .extras) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        needsPush = try c.decodeIfPresent(Bool.self, forKey: .needsPush) ?? false
    }

    /// Everything a person can actually change, ignoring the sync bookkeeping.
    /// Used to tell a real edit from a no-op, so `updatedAt` does not move — and
    /// trigger a pointless sync — every time a view writes the same day back.
    func contentEquals(_ other: DayEntry) -> Bool {
        start == other.start && end == other.end
            && workedMinutesOverride == other.workedMinutesOverride
            && extras == other.extras && note == other.note
            && deletedAt == other.deletedAt
    }

    /// Raw end - start, in minutes. Handles a shift that crosses midnight.
    var spanMinutes: Int? {
        guard let start, let end else { return nil }
        var minutes = Int((end.timeIntervalSince(start) / 60.0).rounded())
        if minutes < 0 { minutes += 24 * 60 }
        return minutes
    }

    /// What the day is actually paid on.
    var workedMinutes: Int {
        if let workedMinutesOverride { return max(0, workedMinutesOverride) }
        return spanMinutes ?? 0
    }

    var hasOverride: Bool { workedMinutesOverride != nil }

    /// True when the override disagrees with the clock times, which is the
    /// case worth flagging in the UI.
    var overrideDiffersFromSpan: Bool {
        guard let workedMinutesOverride, let spanMinutes else { return false }
        return workedMinutesOverride != spanMinutes
    }

    var isWorked: Bool { workedMinutes > 0 }

    var hasAnyData: Bool {
        start != nil || end != nil || workedMinutesOverride != nil
            || !extras.isEmpty || !note.isEmpty
    }

    var extrasTotal: Decimal {
        extras.reduce(Decimal(0)) { $0 + $1.amount }
    }
}

// MARK: - Period bookkeeping

struct PeriodRecord: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    /// Which employer's fortnight this is. Two jobs on different cycles can
    /// both have a period starting on the same date.
    var jobID: UUID = Job.unassigned
    /// Start of day of the period's first day. With the job, the key.
    var startDate: Date
    var lastExportedAt: Date?
    var sentAt: Date?
    /// A path on this machine; never leaves it.
    var exportFolderPath: String?
    var updatedAt: Date = .distantPast
    var needsPush: Bool = true

    enum CodingKeys: String, CodingKey {
        case id, jobID, startDate, lastExportedAt, sentAt, exportFolderPath, updatedAt, needsPush
    }

    init(id: UUID = UUID(), jobID: UUID = Job.unassigned, startDate: Date,
         lastExportedAt: Date? = nil, sentAt: Date? = nil, exportFolderPath: String? = nil,
         updatedAt: Date = Date(), needsPush: Bool = true) {
        self.updatedAt = updatedAt; self.needsPush = needsPush
        self.id = id; self.jobID = jobID; self.startDate = startDate
        self.lastExportedAt = lastExportedAt; self.sentAt = sentAt
        self.exportFolderPath = exportFolderPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        jobID = try c.decodeIfPresent(UUID.self, forKey: .jobID) ?? Job.unassigned
        startDate = try c.decode(Date.self, forKey: .startDate)
        lastExportedAt = try c.decodeIfPresent(Date.self, forKey: .lastExportedAt)
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt)
        exportFolderPath = try c.decodeIfPresent(String.self, forKey: .exportFolderPath)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        // Absent in a file from before these synced, when none had been sent.
        needsPush = try c.decodeIfPresent(Bool.self, forKey: .needsPush) ?? true
    }
}

/// A clock-in that has not been clocked out yet. Persisted, so it survives a
/// quit or a crash — pauses included.
struct ActiveClock: Codable, Hashable {
    /// Who you are on the clock for. There is only ever one running session —
    /// you cannot be in two places — but it has to know whose day it lands in
    /// when you clock out.
    var jobID: UUID = Job.unassigned
    /// Editable while the clock runs, for when you started before you
    /// remembered to press the button.
    var startedAt: Date
    /// Seconds banked from pauses that have already finished.
    var bankedPauseSeconds: Int
    /// When the pause in progress began. nil while running.
    var pausedSince: Date?
    var updatedAt: Date
    /// True until the server has this exact session. A running clock that
    /// nobody else knows about must always be sent, never cleared.
    var needsPush: Bool

    func contentEquals(_ o: ActiveClock) -> Bool {
        jobID == o.jobID && abs(startedAt.timeIntervalSince(o.startedAt)) < 1
            && bankedPauseSeconds == o.bankedPauseSeconds
            && (pausedSince == nil) == (o.pausedSince == nil)
            && abs((pausedSince ?? startedAt).timeIntervalSince(o.pausedSince ?? o.startedAt)) < 1
    }

    init(jobID: UUID = Job.unassigned, startedAt: Date,
         bankedPauseSeconds: Int = 0, pausedSince: Date? = nil,
         updatedAt: Date = Date(), needsPush: Bool = true) {
        self.updatedAt = updatedAt
        self.needsPush = needsPush
        self.jobID = jobID
        self.startedAt = startedAt
        self.bankedPauseSeconds = bankedPauseSeconds
        self.pausedSince = pausedSince
    }

    var isPaused: Bool { pausedSince != nil }

    /// Clock in to now, pauses included. This is the span the timesheet shows.
    func elapsedSeconds(at date: Date) -> Int {
        max(0, Int(date.timeIntervalSince(startedAt)))
    }

    /// Everything paused so far, including a pause still running.
    func pausedSeconds(at date: Date) -> Int {
        var total = max(0, bankedPauseSeconds)
        if let pausedSince {
            total += max(0, Int(date.timeIntervalSince(pausedSince)))
        }
        return total
    }

    /// What actually gets paid: the elapsed time less the pauses.
    func workedSeconds(at date: Date) -> Int {
        max(0, elapsedSeconds(at: date) - pausedSeconds(at: date))
    }

    // Written by hand so a store saved before pausing existed still decodes.
    enum CodingKeys: String, CodingKey {
        case jobID, startedAt, bankedPauseSeconds, pausedSince, updatedAt, needsPush
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decodeIfPresent(UUID.self, forKey: .jobID) ?? Job.unassigned
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        bankedPauseSeconds = try c.decodeIfPresent(Int.self, forKey: .bankedPauseSeconds) ?? 0
        pausedSince = try c.decodeIfPresent(Date.self, forKey: .pausedSince)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        needsPush = try c.decodeIfPresent(Bool.self, forKey: .needsPush) ?? true
    }
}

// MARK: - Settings

/// The pay half of a store written before jobs existed. Captured only while
/// decoding such a file, so the migration in `Store` can build the first job
/// out of it; never encoded, and nil at all other times.
struct LegacyPay {
    var payType: PayType
    var rate: Decimal
    var currencyCode: String
    var periodAnchor: Date
    var extras: [ExtraDefinition]
    var bossEmail: String
}

/// What belongs to you and to the app, rather than to any one employer.
/// Everything about pay moved to `Job` when a second employer arrived.
struct Settings: Codable {
    var yourName: String = ""
    var launchAtLogin: Bool = false
    /// What the menu bar item shows, for whichever job is selected.
    var menuBarStat: MenuBarStat = .session
    /// When these last changed, so sync can tell which device is newer.
    var updatedAt: Date = .distantPast
    /// Set when this device changes them, cleared once the server has them.
    var needsPush: Bool = false

    /// Set only while loading a pre-jobs store. Read and cleared by `Store`.
    var legacyPay: LegacyPay?

    // Decoded key by key, every one optional. A store written before a setting
    // existed must still load: the whole file is read with `try?`, so one
    // missing key would throw, fall back to defaults, and take every recorded
    // day with it on the next save.
    enum CodingKeys: String, CodingKey {
        case yourName, launchAtLogin, menuBarStat, updatedAt, needsPush
        // Pre-jobs keys, read for migration and never written again.
        case payType, rate, currencyCode, periodAnchor, extras, bossEmail
    }

    init(yourName: String = "", launchAtLogin: Bool = false,
         menuBarStat: MenuBarStat = .session, updatedAt: Date = .distantPast,
         needsPush: Bool = false) {
        self.yourName = yourName
        self.launchAtLogin = launchAtLogin
        self.menuBarStat = menuBarStat
        self.updatedAt = updatedAt
        self.needsPush = needsPush
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        yourName = try c.decodeIfPresent(String.self, forKey: .yourName) ?? ""
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        menuBarStat = try c.decodeIfPresent(MenuBarStat.self, forKey: .menuBarStat) ?? .session
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        needsPush = try c.decodeIfPresent(Bool.self, forKey: .needsPush) ?? false

        // A file from before jobs existed carries the pay fields right here.
        // Keep them so the migration has something to build the first job out
        // of; a file from after has none of them and this stays nil.
        if c.contains(.rate) || c.contains(.payType) || c.contains(.periodAnchor) {
            legacyPay = LegacyPay(
                payType: try c.decodeIfPresent(PayType.self, forKey: .payType) ?? .hourly,
                rate: try c.decodeIfPresent(Decimal.self, forKey: .rate) ?? 0,
                currencyCode: try c.decodeIfPresent(String.self, forKey: .currencyCode) ?? "CAD",
                periodAnchor: try c.decodeIfPresent(Date.self, forKey: .periodAnchor)
                    ?? Job.defaultAnchor(),
                extras: try c.decodeIfPresent([ExtraDefinition].self, forKey: .extras) ?? [],
                bossEmail: try c.decodeIfPresent(String.self, forKey: .bossEmail) ?? "")
        }
    }

    /// Written by hand so the migration scratch field never reaches the file.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(yourName, forKey: .yourName)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(menuBarStat, forKey: .menuBarStat)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(needsPush, forKey: .needsPush)
    }

    static func makeDefault() -> Settings { Settings() }
}

// MARK: - Root

struct Store: Codable {
    var settings: Settings
    /// At least one, always. Index order is display order.
    var jobs: [Job] = []
    var days: [DayEntry] = []
    var periods: [PeriodRecord] = []
    /// At most one running session per employer, and they are independent: you
    /// can be on the clock for two at once. Never more than one entry per job.
    var activeClocks: [ActiveClock] = []
    /// Which job's tab is open. Kept in the file so the app reopens where you
    /// left it rather than on the first employer every time.
    var selectedJobID: UUID?
    /// Things that no longer exist here but whose ending the server has not
    /// heard about yet. Without these a stopped clock would simply be sent
    /// back by the next sync, still running.
    var stoppedClocks: [Ended] = []
    var deletedJobs: [Ended] = []

    struct Ended: Codable, Hashable {
        var jobID: UUID
        var at: Date
    }

    /// Set by `normalise` when loading had to change something — an upgrade
    /// from a pre-jobs file, or an orphaned row adopted. Not persisted; it
    /// exists so the controller can write the result back immediately.
    ///
    /// Without that write, the file on disk stays in the old shape and the
    /// upgrade is redone on every launch, minting a different job id each
    /// time. Nothing is lost, because orphans are re-adopted, but no id is
    /// ever stable — and an id that changes under you is how a day ends up
    /// filed against an employer who no longer exists.
    var needsImmediateSave: Bool = false

    enum CodingKeys: String, CodingKey {
        case settings, jobs, days, periods, activeClocks, selectedJobID
        case stoppedClocks, deletedJobs
        /// Pre-multiple-timers key: a single running session. Read for the
        /// upgrade, never written again.
        case activeClock
    }

    init(settings: Settings, jobs: [Job] = [], days: [DayEntry] = [],
         periods: [PeriodRecord] = [], activeClocks: [ActiveClock] = [],
         selectedJobID: UUID? = nil) {
        self.settings = settings; self.jobs = jobs; self.days = days
        self.periods = periods; self.activeClocks = activeClocks
        self.selectedJobID = selectedJobID
        normalise()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decode(Settings.self, forKey: .settings)
        jobs = try c.decodeIfPresent([Job].self, forKey: .jobs) ?? []
        days = try c.decodeIfPresent([DayEntry].self, forKey: .days) ?? []
        periods = try c.decodeIfPresent([PeriodRecord].self, forKey: .periods) ?? []
        activeClocks = try c.decodeIfPresent([ActiveClock].self, forKey: .activeClocks) ?? []
        // A store written when there could only be one running session carries
        // it under the old key. Losing it here would destroy a clock that is
        // genuinely running, which has happened once already.
        if activeClocks.isEmpty,
           let single = try c.decodeIfPresent(ActiveClock.self, forKey: .activeClock) {
            activeClocks = [single]
        }
        selectedJobID = try c.decodeIfPresent(UUID.self, forKey: .selectedJobID)
        stoppedClocks = try c.decodeIfPresent([Ended].self, forKey: .stoppedClocks) ?? []
        deletedJobs = try c.decodeIfPresent([Ended].self, forKey: .deletedJobs) ?? []
        normalise()
    }

    /// Written by hand because CodingKeys carries the pre-multiple-timers
    /// `activeClock` case for reading, and that key has no property to pair
    /// with. It is never written back: once a file has been through here it is
    /// in the new shape.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)
        try c.encode(jobs, forKey: .jobs)
        try c.encode(days, forKey: .days)
        try c.encode(periods, forKey: .periods)
        try c.encode(activeClocks, forKey: .activeClocks)
        try c.encodeIfPresent(selectedJobID, forKey: .selectedJobID)
        try c.encode(stoppedClocks, forKey: .stoppedClocks)
        try c.encode(deletedJobs, forKey: .deletedJobs)
    }

    /// Makes the store coherent whatever it was loaded from: there is always
    /// at least one job, every day and period belongs to one that exists, and
    /// the selected tab points at something real.
    ///
    /// This is also the upgrade path. A store written before jobs existed has
    /// its pay settings lifted into a first job, and every day it already held
    /// is adopted by that job — so an existing fortnight carries over intact
    /// rather than appearing empty under a new employer.
    mutating func normalise() {
        let before = (jobs.count, selectedJobID, settings.legacyPay != nil, activeClocks.count)
        if jobs.isEmpty {
            let legacy = settings.legacyPay
            jobs = [Job(name: Job.nameFromBossEmail(legacy?.bossEmail ?? ""),
                        payType: legacy?.payType ?? .hourly,
                        rate: legacy?.rate ?? 0,
                        currencyCode: legacy?.currencyCode ?? "CAD",
                        periodAnchor: legacy?.periodAnchor ?? Job.defaultAnchor(),
                        extras: legacy?.extras
                            ?? [ExtraDefinition(name: "Transit", defaultAmount: 10)],
                        bossEmail: legacy?.bossEmail ?? "",
                        // A migrated job has to look to sync exactly like one
                        // the server already knows about, or the first sync
                        // would push defaults over real settings.
                        updatedAt: settings.updatedAt,
                        needsPush: settings.needsPush)]
        }
        settings.legacyPay = nil

        for (i, _) in jobs.enumerated() where jobs[i].sortIndex == 0 { jobs[i].sortIndex = i }
        jobs.sort { $0.sortIndex < $1.sortIndex }

        // Anything orphaned — by the upgrade, or by a job that was removed —
        // is adopted by the first job rather than becoming invisible.
        let known = Set(jobs.map(\.id))
        let primary = jobs[0].id
        // Counted before the adoption below, not after — afterwards there are
        // none left to find.
        let orphansAdopted = days.contains { !known.contains($0.jobID) }
            || periods.contains { !known.contains($0.jobID) }
        for i in days.indices where !known.contains(days[i].jobID) { days[i].jobID = primary }
        for i in periods.indices where !known.contains(periods[i].jobID) { periods[i].jobID = primary }
        for i in activeClocks.indices where !known.contains(activeClocks[i].jobID) {
            activeClocks[i].jobID = primary
        }
        // One session per employer. Two clocks on the same job can only come
        // from a file that has been repaired into that state; the earlier
        // start is the one a person actually began.
        var seenJobs = Set<UUID>()
        activeClocks = activeClocks
            .sorted { $0.startedAt < $1.startedAt }
            .filter { seenJobs.insert($0.jobID).inserted }
        if selectedJobID == nil || !known.contains(selectedJobID!) {
            selectedJobID = primary
        }

        needsImmediateSave = before.2
            || before.0 != jobs.count
            || before.1 != selectedJobID
            || before.3 != activeClocks.count
            || orphansAdopted
    }

    /// The first tab.
    var primaryJobID: UUID { jobs.first?.id ?? Job.unassigned }

    static func makeDefault() -> Store {
        Store(settings: .makeDefault(),
              jobs: [Job(name: "My job", periodAnchor: Job.defaultAnchor(),
                         extras: [ExtraDefinition(name: "Transit", defaultAmount: 10)])])
    }
}
