import Foundation

/// How a job's work is grouped for billing.
enum PayCycle: String, Codable, CaseIterable, Identifiable {
    /// Fourteen days rolling from an anchor date. The default, and what an
    /// employer on a payroll uses.
    case fortnight
    /// No periods at all: every day you have ever clocked for this job, in one
    /// running total. What a fixed job of work uses — you bill it when it is
    /// done, not every second Friday.
    case contract

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fortnight: return "Fortnight"
        case .contract:  return "Contract"
        }
    }

    var explanation: String {
        switch self {
        case .fortnight:
            return "Hours are grouped into 14-day periods rolling from the date below, and you send a timesheet for each one."
        case .contract:
            return "No periods. Every day you have clocked for this job adds to one running total, which you bill when the work is done."
        }
    }
}

/// One employer. Everything that can differ between the people you work for
/// lives here: the rate, how that rate is applied, when their fortnight
/// starts, what you charge them per day, and who the timesheet goes to.
///
/// Days belong to a job, not just to a date, so the same Tuesday can hold a
/// morning for one employer and an afternoon for another.
struct Job: Codable, Identifiable, Hashable {
    /// Days, periods and the running clock all point at this. It must never be
    /// regenerated for an existing job or their rows become orphans.
    var id: UUID = UUID()
    var name: String
    var payType: PayType = .hourly
    var rate: Decimal = 0
    var currencyCode: String = "CAD"
    /// Any one period start date. Periods roll forward and back in 14-day
    /// steps from here, and each employer gets their own cycle.
    var periodAnchor: Date
    /// Whether this job is billed by the fortnight or as one contract.
    var cycle: PayCycle = .fortnight
    var extras: [ExtraDefinition] = []
    var bossEmail: String = ""
    /// Which of the tab tints this job wears. Wraps, so there is no limit on
    /// how many jobs you can have.
    var colorIndex: Int = 0
    /// Hidden from the tabs without destroying the hours. A job you no longer
    /// work for still has periods you may need to look up.
    var archived: Bool = false
    var sortIndex: Int = 0

    /// Moves on every real edit, so sync can tell which copy is newer.
    var updatedAt: Date = .distantPast
    var needsPush: Bool = false

    /// The id carried by rows loaded from a store written before jobs existed.
    /// The migration in `Store` swaps it for the first real job's id.
    static let unassigned = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    // Decoded key by key, every one optional bar the id, so a job written by a
    // later version with extra fields still loads here.
    enum CodingKeys: String, CodingKey {
        case id, name, payType, rate, currencyCode, periodAnchor, cycle, extras
        case bossEmail, colorIndex, archived, sortIndex, updatedAt, needsPush
    }

    init(id: UUID = UUID(), name: String, payType: PayType = .hourly, rate: Decimal = 0,
         currencyCode: String = "CAD", periodAnchor: Date, cycle: PayCycle = .fortnight,
         extras: [ExtraDefinition] = [],
         bossEmail: String = "", colorIndex: Int = 0, archived: Bool = false,
         sortIndex: Int = 0, updatedAt: Date = .distantPast, needsPush: Bool = false) {
        self.id = id
        self.name = name
        self.payType = payType
        self.rate = rate
        self.currencyCode = currencyCode
        self.periodAnchor = periodAnchor
        self.cycle = cycle
        self.extras = extras
        self.bossEmail = bossEmail
        self.colorIndex = colorIndex
        self.archived = archived
        self.sortIndex = sortIndex
        self.updatedAt = updatedAt
        self.needsPush = needsPush
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Job"
        payType = try c.decodeIfPresent(PayType.self, forKey: .payType) ?? .hourly
        rate = try c.decodeIfPresent(Decimal.self, forKey: .rate) ?? 0
        currencyCode = try c.decodeIfPresent(String.self, forKey: .currencyCode) ?? "CAD"
        periodAnchor = try c.decodeIfPresent(Date.self, forKey: .periodAnchor)
            ?? Job.defaultAnchor()
        cycle = try c.decodeIfPresent(PayCycle.self, forKey: .cycle) ?? .fortnight
        extras = try c.decodeIfPresent([ExtraDefinition].self, forKey: .extras) ?? []
        bossEmail = try c.decodeIfPresent(String.self, forKey: .bossEmail) ?? ""
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        sortIndex = try c.decodeIfPresent(Int.self, forKey: .sortIndex) ?? 0
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        needsPush = try c.decodeIfPresent(Bool.self, forKey: .needsPush) ?? false
    }

    /// Everything a person can change, ignoring sync bookkeeping — so saving
    /// the same job back does not look like an edit.
    func contentEquals(_ other: Job) -> Bool {
        name == other.name && payType == other.payType && rate == other.rate
            && currencyCode == other.currencyCode && periodAnchor == other.periodAnchor
            && cycle == other.cycle
            && extras == other.extras && bossEmail == other.bossEmail
            && colorIndex == other.colorIndex && archived == other.archived
            && sortIndex == other.sortIndex
    }

    /// The extras marked "on by default", ready to attach to a new day.
    var defaultExtras: [ExtraApplied] {
        extras.filter(\.onByDefault)
            .map { ExtraApplied(definitionID: $0.id, name: $0.name, amount: $0.defaultAmount) }
    }

    /// Most recent Monday, so a new job's cycle lines up with a work week
    /// until a real anchor is set.
    static func defaultAnchor(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)   // 1 = Sunday
        return calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: today) ?? today
    }

    /// A readable name to give the job built out of a pre-jobs store, taken
    /// from whoever the timesheets were being sent to.
    static func nameFromBossEmail(_ email: String) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespaces)
        guard let at = trimmed.firstIndex(of: "@") else { return "My job" }
        let domain = trimmed[trimmed.index(after: at)...]
        guard let label = domain.split(separator: ".").first, !label.isEmpty else { return "My job" }
        return label.prefix(1).uppercased() + label.dropFirst()
    }
}

/// Identity for a day. The job has to be part of it: two employers can both
/// have hours on the same Tuesday, and those are two different rows.
///
/// This must stay stable across redraws. The day list builds blank stand-ins
/// for empty days on every pass, and an identity that changed each time would
/// make SwiftUI discard and rebuild every row — which each rebuild then writes
/// back to the store, an endless loop. That bug has been here once already.
struct DayKey: Hashable {
    let jobID: UUID
    let date: Date
}
