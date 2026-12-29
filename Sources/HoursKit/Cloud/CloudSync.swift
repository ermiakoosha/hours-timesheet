import Foundation

/// The shape of everything that crosses the wire, and nothing else. No network
/// and no storage here, so it can be checked on its own.
///
/// Mirrored by web/site/sync.js. Every synced thing — you, an employer, a day,
/// a running clock, a period's "sent" stamp — is one row in one table, told
/// apart by `kind`. Five kinds, one rule for each: if this device has an edit
/// it has not sent, ours goes up; otherwise the server's copy is the truth.
enum CloudSync {

    // MARK: Dates

    /// A timesheet day is a calendar date. Formatting through UTC would push an
    /// evening shift onto the next day and the entry would move.
    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(fromDayString s: String, calendar: Calendar = .current) -> Date? {
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Postgres hands back timestamps with anywhere from zero to six digits of
    /// fractional seconds, and with either `Z` or `+00:00`. One formatter does
    /// not cover that, so try the shapes rather than fail on an unexpected one.
    static func timestamp(from string: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        // Postgres microseconds exceed what ISO8601DateFormatter accepts.
        var s = string
        if let dot = s.firstIndex(of: "."), let plusOrZ = s[dot...].firstIndex(where: { $0 == "+" || $0 == "Z" || $0 == "-" }) {
            let frac = s[s.index(after: dot)..<plusOrZ]
            if frac.count > 3 {
                s.replaceSubrange(s.index(after: dot)..<plusOrZ, with: frac.prefix(3))
            }
        }
        return withFraction.date(from: s) ?? plain.date(from: s) ?? plain.date(from: string)
    }

    static func timestampString(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    // MARK: Rows

    enum Kind: String, Codable { case person, job, day, clock, period }

    struct PersonData: Codable, Equatable {
        var yourName: String?
        var menuBarStat: String?
    }

    struct JobData: Codable, Equatable {
        var name: String?
        var payType: String?
        var rate: Decimal?
        var currencyCode: String?
        var periodAnchor: String?
        var cycle: String?
        var extras: [ExtraDefinition]?
        var bossEmail: String?
        var colorIndex: Int?
        var archived: Bool?
        var sortIndex: Int?
    }

    struct DayData: Codable, Equatable {
        var jobID: String
        var date: String
        var start: String?
        var end: String?
        var worked: Int?
        var extras: [ExtraApplied]?
        var note: String?
    }

    struct ClockData: Codable, Equatable {
        var startedAt: String
        var bankedPauseSeconds: Int?
        var pausedSince: String?
    }

    struct PeriodData: Codable, Equatable {
        var jobID: String
        var start: String
        var sentAt: String?
        var lastExportedAt: String?
    }

    enum Body: Equatable {
        case person(PersonData), job(JobData), day(DayData), clock(ClockData), period(PeriodData)
        /// A tombstone has no contents worth reading.
        case empty
    }

    struct Row: Codable, Equatable {
        var kind: Kind
        var id: String
        var body: Body
        var deletedAt: Date?
        var updatedAt: Date = .distantPast
        var rev: Int64 = 0
        /// Set only when sending.
        var userID: String?
        /// The local edit this row was made from, so that confirming it cannot
        /// mark a *later* edit, typed while the request was in the air, as sent.
        var localStamp: Date = .distantPast

        var isDeleted: Bool { deletedAt != nil }
        var key: String { "\(kind.rawValue):\(id)" }

        enum CodingKeys: String, CodingKey { case user_id, kind, id, data, deleted_at, updated_at, rev }

        init(kind: Kind, id: String, body: Body, deletedAt: Date? = nil,
             updatedAt: Date = .distantPast, localStamp: Date = .distantPast) {
            self.kind = kind; self.id = id; self.body = body
            self.deletedAt = deletedAt; self.updatedAt = updatedAt; self.localStamp = localStamp
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(Kind.self, forKey: .kind)
            id = try c.decode(String.self, forKey: .id)
            rev = try c.decodeIfPresent(Int64.self, forKey: .rev) ?? 0
            deletedAt = try c.decodeIfPresent(String.self, forKey: .deleted_at)
                .flatMap(CloudSync.timestamp(from:))
            updatedAt = try c.decodeIfPresent(String.self, forKey: .updated_at)
                .flatMap(CloudSync.timestamp(from:)) ?? .distantPast
            if deletedAt != nil { body = .empty; return }
            switch kind {
            case .person: body = .person(try c.decode(PersonData.self, forKey: .data))
            case .job:    body = .job(try c.decode(JobData.self, forKey: .data))
            case .day:    body = .day(try c.decode(DayData.self, forKey: .data))
            case .clock:  body = .clock(try c.decode(ClockData.self, forKey: .data))
            case .period: body = .period(try c.decode(PeriodData.self, forKey: .data))
            }
        }

        /// Every key is always present, null included: a bulk write whose
        /// objects do not all have the same keys is refused outright.
        /// `updated_at` and `rev` are never sent; the database assigns both.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(userID, forKey: .user_id)
            try c.encode(kind, forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(deletedAt.map(CloudSync.timestampString), forKey: .deleted_at)
            switch body {
            case .person(let d): try c.encode(d, forKey: .data)
            case .job(let d):    try c.encode(d, forKey: .data)
            case .day(let d):    try c.encode(d, forKey: .data)
            case .clock(let d):  try c.encode(d, forKey: .data)
            case .period(let d): try c.encode(d, forKey: .data)
            case .empty:         try c.encode([String: String](), forKey: .data)
            }
        }
    }

    /// One unreadable row must not stop every other row from syncing.
    struct Lenient: Decodable {
        let row: Row?
        let rev: Int64
        private enum K: String, CodingKey { case rev }
        init(from decoder: Decoder) throws {
            row = try? Row(from: decoder)
            rev = (try? decoder.container(keyedBy: K.self).decode(Int64.self, forKey: .rev)) ?? 0
        }
    }

    // MARK: Ids

    static func dayID(_ jobID: UUID, _ date: Date, calendar: Calendar = .current) -> String {
        "\(jobID.uuidString)/\(dayString(date, calendar: calendar))"
    }

    /// "JOB/2026-09-10" back into its two halves.
    static func splitDayID(_ id: String, calendar: Calendar = .current) -> (jobID: UUID, date: Date)? {
        let parts = id.split(separator: "/")
        guard parts.count == 2, let job = UUID(uuidString: String(parts[0])),
              let date = date(fromDayString: String(parts[1]), calendar: calendar) else { return nil }
        return (job, date)
    }

    // MARK: Out

    static func row(from s: Settings) -> Row {
        Row(kind: .person, id: "me",
            body: .person(PersonData(yourName: s.yourName, menuBarStat: s.menuBarStat.rawValue)),
            localStamp: s.updatedAt)
    }

    static func row(from j: Job, calendar: Calendar = .current) -> Row {
        Row(kind: .job, id: j.id.uuidString,
            body: .job(JobData(name: j.name, payType: j.payType.rawValue, rate: j.rate,
                               currencyCode: j.currencyCode,
                               periodAnchor: dayString(j.periodAnchor, calendar: calendar),
                               cycle: j.cycle.rawValue, extras: j.extras, bossEmail: j.bossEmail,
                               colorIndex: j.colorIndex, archived: j.archived, sortIndex: j.sortIndex)),
            localStamp: j.updatedAt)
    }

    static func row(from d: DayEntry, calendar: Calendar = .current) -> Row {
        Row(kind: .day, id: dayID(d.jobID, d.date, calendar: calendar),
            body: .day(DayData(jobID: d.jobID.uuidString,
                               date: dayString(d.date, calendar: calendar),
                               start: d.start.map(timestampString), end: d.end.map(timestampString),
                               worked: d.workedMinutesOverride, extras: d.extras, note: d.note)),
            deletedAt: d.deletedAt, localStamp: d.updatedAt)
    }

    static func row(from k: ActiveClock) -> Row {
        Row(kind: .clock, id: k.jobID.uuidString,
            body: .clock(ClockData(startedAt: timestampString(k.startedAt),
                                   bankedPauseSeconds: k.bankedPauseSeconds,
                                   pausedSince: k.pausedSince.map(timestampString))),
            localStamp: k.updatedAt)
    }

    static func row(from p: PeriodRecord, calendar: Calendar = .current) -> Row {
        Row(kind: .period, id: dayID(p.jobID, p.startDate, calendar: calendar),
            body: .period(PeriodData(jobID: p.jobID.uuidString,
                                     start: dayString(p.startDate, calendar: calendar),
                                     sentAt: p.sentAt.map(timestampString),
                                     lastExportedAt: p.lastExportedAt.map(timestampString))),
            localStamp: p.updatedAt)
    }

    // MARK: In

    /// Onto the local copy where there is one, so a field the row does not
    /// carry keeps its value instead of being reset.
    static func job(from row: Row, onto existing: Job?, calendar: Calendar = .current) -> Job? {
        guard case .job(let d) = row.body, let id = UUID(uuidString: row.id) else { return nil }
        var j = existing ?? Job(id: id, name: "Job", periodAnchor: Job.defaultAnchor())
        j.id = id
        if let v = d.name { j.name = v }
        if let v = d.payType.flatMap(PayType.init(rawValue:)) { j.payType = v }
        // Four places, like the column it came from: 18.55 may arrive as 18.550000000000001.
        if let v = d.rate { j.rate = PayMath.round(v, places: 4) }
        if let v = d.currencyCode { j.currencyCode = v }
        if let v = d.periodAnchor.flatMap({ date(fromDayString: $0, calendar: calendar) }) { j.periodAnchor = v }
        if let v = d.cycle.flatMap(PayCycle.init(rawValue:)) { j.cycle = v }
        if let v = d.extras { j.extras = v }
        if let v = d.bossEmail { j.bossEmail = v }
        if let v = d.colorIndex { j.colorIndex = v }
        if let v = d.archived { j.archived = v }
        if let v = d.sortIndex { j.sortIndex = v }
        j.updatedAt = row.updatedAt
        j.needsPush = false
        return j
    }

    static func day(from row: Row, calendar: Calendar = .current) -> DayEntry? {
        guard let key = splitDayID(row.id, calendar: calendar) else { return nil }
        if row.isDeleted {
            return DayEntry(jobID: key.jobID, date: key.date,
                            updatedAt: row.updatedAt, deletedAt: row.deletedAt)
        }
        guard case .day(let d) = row.body else { return nil }
        return DayEntry(jobID: key.jobID, date: key.date,
                        start: d.start.flatMap(timestamp(from:)), end: d.end.flatMap(timestamp(from:)),
                        workedMinutesOverride: d.worked, extras: d.extras ?? [], note: d.note ?? "",
                        updatedAt: row.updatedAt)
    }

    static func clock(from row: Row) -> ActiveClock? {
        guard case .clock(let d) = row.body, let job = UUID(uuidString: row.id),
              let started = timestamp(from: d.startedAt) else { return nil }
        return ActiveClock(jobID: job, startedAt: started,
                           bankedPauseSeconds: d.bankedPauseSeconds ?? 0,
                           pausedSince: d.pausedSince.flatMap(timestamp(from:)),
                           updatedAt: row.updatedAt, needsPush: false)
    }
}
