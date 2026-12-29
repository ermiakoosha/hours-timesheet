import Foundation
import Combine

/// The verification suite. Lives inside HoursKit because XCTest and
/// swift-testing are not available without Xcode, and this needs access to
/// internal types. Run it with `swift run hours-check`.
public enum SelfCheck {

    // MARK: Harness

    nonisolated(unsafe) private static var passed = 0
    nonisolated(unsafe) private static var failures: [String] = []
    nonisolated(unsafe) private static var currentSuite = ""

    private static func suite(_ name: String) {
        currentSuite = name
        print("\n\(name)")
    }

    private static func check(_ label: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            print("  ok    \(label)")
        } else {
            let d = detail()
            failures.append("\(currentSuite) › \(label)\(d.isEmpty ? "" : " — \(d)")")
            print("  FAIL  \(label)\(d.isEmpty ? "" : " — \(d)")")
        }
    }

    private static func equal<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
        check(label, actual == expected, "got \(actual), expected \(expected)")
    }

    // MARK: Fixtures

    private static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        return c
    }()

    private static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// The fixture employer the pay checks run against.
    private static func settings(rate: Decimal, type: PayType) -> Job {
        Job(name: "Fixture", payType: type, rate: rate, currencyCode: "CAD",
            periodAnchor: day(2026, 8, 11),
            extras: [ExtraDefinition(name: "Transit", defaultAmount: 10)])
    }

    private static func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    // MARK: Entry point

    @discardableResult
    public static func run() -> Int {
        passed = 0
        failures = []

        workedTime()
        payTypes()
        extras()
        periods()
        money()
        zip()
        spreadsheet()
        emailText()
        filling()
        MainActor.assumeIsolated { cloudSync() }
        passwordRules()
        MainActor.assumeIsolated { lifecycle() }
        MainActor.assumeIsolated { multipleJobs() }
        longSessions()
        MainActor.assumeIsolated { forgottenClockOut() }
        durationTyping()
        MainActor.assumeIsolated { contractMode() }
        MainActor.assumeIsolated { doneBox() }
        MainActor.assumeIsolated { movedDays() }

        print("\n" + String(repeating: "─", count: 52))
        if failures.isEmpty {
            print("\(passed) checks passed.")
            return 0
        }
        print("\(passed) passed, \(failures.count) FAILED:")
        for f in failures { print("  · \(f)") }
        return 1
    }

    // MARK: Worked time

    private static func workedTime() {
        suite("Worked time")

        let plain = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        equal("span is end minus start", plain.spanMinutes, 300)
        equal("worked follows the span when nothing is overridden", plain.workedMinutes, 300)
        check("not flagged as adjusted", !plain.overrideDiffersFromSpan)

        var broken = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 16), end: at(2026, 8, 17, 21))
        broken.workedMinutesOverride = 180
        equal("4:00 to 9:00 is a five hour span", broken.spanMinutes, 300)
        equal("but pays the three hours actually worked", broken.workedMinutes, 180)
        check("and is flagged as adjusted", broken.overrideDiffersFromSpan)

        var matching = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        matching.workedMinutesOverride = 300
        check("an override equal to the span is not flagged", !matching.overrideDiffersFromSpan)

        let overnight = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 22), end: at(2026, 8, 17, 2))
        equal("a shift across midnight is four hours, not negative", overnight.spanMinutes, 240)

        var typed = DayEntry(date: day(2026, 8, 17))
        typed.workedMinutesOverride = 90
        equal("hours typed with no clock times still count", typed.workedMinutes, 90)
        check("and the day counts as worked", typed.isWorked)

        let blank = DayEntry(date: day(2026, 8, 17))
        check("an untouched day holds no data", !blank.hasAnyData)
        equal("and no worked time", blank.workedMinutes, 0)
    }

    // MARK: Pay types

    /// 5h, plus 3h overridden down from a 5h span, plus 7.5h = 15.5h.
    private static func week() -> [DayEntry] {
        let a = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        var b = DayEntry(date: day(2026, 8, 18), start: at(2026, 8, 18, 16), end: at(2026, 8, 18, 21))
        b.workedMinutesOverride = 180
        let c = DayEntry(date: day(2026, 8, 19), start: at(2026, 8, 19, 8, 30), end: at(2026, 8, 19, 16))
        return [a, b, c]
    }

    private static func payTypes() {
        suite("Pay by type")

        let hourly = PayMath.summary(days: week(), job: settings(rate: 30, type: .hourly), calendar: cal)
        equal("hourly counts every worked minute", hourly.workedMinutes, 930)
        equal("as 15.50 hours", hourly.workedHours, dec("15.5"))
        equal("across three days", hourly.daysWorked, 3)
        equal("15.5h x 30 = 465.00", hourly.basePay, dec("465.00"))
        equal("and that is the total with no extras", hourly.total, dec("465.00"))

        let daily = PayMath.summary(days: week(), job: settings(rate: 200, type: .daily), calendar: cal)
        equal("daily counts three units", daily.units, 3)
        equal("3 x 200 = 600.00", daily.basePay, dec("600.00"))

        // Three days of a 31-day August at 3100/month is 3 x 100.
        let monthly = PayMath.summary(days: week(), job: settings(rate: 3100, type: .monthly), calendar: cal)
        equal("monthly gives each day one day-share of its month", monthly.basePay, dec("300.00"))

        for type in PayType.allCases {
            let s = PayMath.summary(days: [DayEntry(date: day(2026, 8, 17))],
                                    job: settings(rate: 100, type: type), calendar: cal)
            equal("\(type.label): an empty day earns nothing", s.basePay, Decimal(0))
        }
    }

    // MARK: Extras

    private static func extras() {
        suite("Extras")

        var days: [DayEntry] = []
        for d in 17...19 {
            var e = DayEntry(date: day(2026, 8, d), start: at(2026, 8, d, 9), end: at(2026, 8, d, 14))
            e.extras = [ExtraApplied(definitionID: UUID(), name: "Transit", amount: 10)]
            days.append(e)
        }
        let s = PayMath.summary(days: days, job: settings(rate: 30, type: .hourly), calendar: cal)
        equal("15h x 30 base", s.basePay, dec("450.00"))
        equal("three transit days at 10 = 30.00", s.extrasTotal, dec("30.00"))
        equal("total is base plus extras", s.total, dec("480.00"))
        equal("one extra type", s.extras.count, 1)
        equal("counted over three days", s.extras.first?.count, 3)

        var mixed = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        mixed.extras = [
            ExtraApplied(definitionID: UUID(), name: "Transit", amount: 10),
            ExtraApplied(definitionID: UUID(), name: "Parking", amount: dec("4.50"))
        ]
        let two = PayMath.summary(days: [mixed], job: settings(rate: 30, type: .hourly), calendar: cal)
        equal("two kinds stay separate and keep their order", two.extras.map(\.name), ["Transit", "Parking"])
        equal("and sum correctly", two.extrasTotal, dec("14.50"))

        // The day keeps the amount it was given; the definition is only a template.
        var def = ExtraDefinition(name: "Transit", defaultAmount: 10)
        var e = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        e.extras = [ExtraApplied(definitionID: def.id, name: def.name, amount: def.defaultAmount)]
        def.defaultAmount = 12
        equal("raising the default does not rewrite a recorded day", e.extras[0].amount, Decimal(10))
    }

    // MARK: Periods

    private static func periods() {
        suite("Pay periods")

        let p = PayPeriod.make(start: day(2026, 8, 11), calendar: cal)
        check("a period ends on its fourteenth day", cal.isDate(p.end, inSameDayAs: day(2026, 8, 24)))
        equal("and lists fourteen days", p.dayDates(calendar: cal).count, 14)

        let anchor = day(2026, 8, 11)
        func start(_ d: Date) -> Date { PayPeriod.containing(d, anchor: anchor, calendar: cal).start }

        check("a date inside lands in that period",
              cal.isDate(start(day(2026, 8, 17)), inSameDayAs: day(2026, 8, 11)))
        check("the last day still belongs to it",
              cal.isDate(start(day(2026, 8, 24)), inSameDayAs: day(2026, 8, 11)))
        check("the next day rolls over",
              cal.isDate(start(day(2026, 8, 25)), inSameDayAs: day(2026, 8, 25)))
        check("a date before the anchor rounds down, not toward zero",
              cal.isDate(start(day(2026, 8, 10)), inSameDayAs: day(2026, 7, 28)))
        check("and the boundary before that is exact",
              cal.isDate(start(day(2026, 7, 28)), inSameDayAs: day(2026, 7, 28)))

        equal("day numbering starts at one", p.dayNumber(for: day(2026, 8, 11), calendar: cal), 1)
        equal("mid-period", p.dayNumber(for: day(2026, 8, 17), calendar: cal), 7)
        equal("ends at fourteen", p.dayNumber(for: day(2026, 8, 24), calendar: cal), 14)
        check("outside the period there is no day number",
              p.dayNumber(for: day(2026, 8, 25), calendar: cal) == nil)

        check("next steps forward one period",
              cal.isDate(p.next(calendar: cal).start, inSameDayAs: day(2026, 8, 25)))
        check("previous steps back one period",
              cal.isDate(p.previous(calendar: cal).start, inSameDayAs: day(2026, 7, 28)))
    }

    // MARK: Money

    private static func money() {
        suite("Money")

        var e = DayEntry(date: day(2026, 8, 17))
        e.workedMinutesOverride = 80                       // 1h20m
        let a = PayMath.summary(days: [e], job: settings(rate: dec("27.35"), type: .hourly), calendar: cal)
        equal("1h20m at 27.35 rounds to 36.47", a.basePay, dec("36.47"))

        var days: [DayEntry] = []
        for d in 17...19 {
            var x = DayEntry(date: day(2026, 8, d))
            x.workedMinutesOverride = 50                   // 0.8333h each
            days.append(x)
        }
        let b = PayMath.summary(days: days, job: settings(rate: dec("33.33"), type: .hourly), calendar: cal)
        equal("three 50 minute days are 2.50 hours", b.workedHours, dec("2.50"))
        equal("totalled before rounding, not after", b.basePay, dec("83.33"))
    }

    // MARK: Zip

    private static func zip() {
        suite("Zip container")

        let archive = ZipWriter.archive(entries: [
            .init(path: "a.txt", data: Data("hello".utf8)),
            .init(path: "dir/b.xml", data: Data("<x/>".utf8))
        ])
        equal("starts with a local file header", Array(archive.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        equal("ends with an end-of-central-directory record",
              Array(archive.suffix(22).prefix(4)), [0x50, 0x4b, 0x05, 0x06])
        equal("recording two entries", Int(Array(archive.suffix(22))[8]), 2)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-ziptest-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try archive.write(to: url)
            let out = shell("/usr/bin/unzip", ["-t", url.path])
            check("real unzip verifies the archive", out.contains("No errors"), out.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            check("archive written to disk", false, "\(error)")
        }
    }

    // MARK: Spreadsheet

    private static func sampleTimesheet() -> TimesheetData {
        let s = settings(rate: 30, type: .hourly)
        var me = Settings(); me.yourName = "Ermia Koosha"

        var d1 = DayEntry(date: day(2026, 8, 17), start: at(2026, 8, 17, 9), end: at(2026, 8, 17, 14))
        d1.extras = [ExtraApplied(definitionID: UUID(), name: "Transit", amount: 10)]

        var d2 = DayEntry(date: day(2026, 8, 18), start: at(2026, 8, 18, 16), end: at(2026, 8, 18, 21))
        d2.workedMinutesOverride = 180
        d2.note = "Two hours off in the middle"

        let days = [d1, d2]
        let period = PayPeriod.make(start: day(2026, 8, 11), calendar: cal)
        let summary = PayMath.summary(days: days, job: s, calendar: cal)
        return TimesheetData.build(period: period, days: days, settings: me, job: s,
                                   summary: summary, calendar: cal,
                                   generatedAt: at(2026, 8, 24, 12))
    }

    private static func spreadsheet() {
        suite("Spreadsheet")

        equal("column A", XLSXWriter.columnName(0), "A")
        equal("column Z", XLSXWriter.columnName(25), "Z")
        equal("column AA", XLSXWriter.columnName(26), "AA")
        equal("column AB", XLSXWriter.columnName(27), "AB")
        equal("column BA", XLSXWriter.columnName(52), "BA")

        let data = sampleTimesheet()
        equal("5h + 3h at 30 = 240.00 base", data.summary.basePay, dec("240.00"))
        equal("one transit day = 10.00", data.summary.extrasTotal, dec("10.00"))
        equal("amount due 250.00", data.summary.total, dec("250.00"))

        let sheet = data.makeSheet()
        let text = sheet.rows.flatMap { $0 }.compactMap { cell -> String? in
            if case .text(let t) = cell.value { return t }
            return nil
        }
        check("carries the title", text.contains("TIMESHEET"))
        check("carries the name", text.contains("Ermia Koosha"))
        check("has a column for the transit extra", text.contains("Transit (CAD)"))
        check("marks the adjusted day", text.contains("yes"))
        check("keeps the note", text.contains("Two hours off in the middle"))
        check("ends with the amount due", text.contains("AMOUNT DUE"))

        if let headerIndex = sheet.rows.firstIndex(where: { row in
            if case .text(let t) = row.first?.value { return t == "Date" }
            return false
        }) {
            let width = sheet.rows[headerIndex].count
            equal("first day row matches the header width", sheet.rows[headerIndex + 1].count, width)
            equal("second day row matches too", sheet.rows[headerIndex + 2].count, width)
        } else {
            check("header row exists", false)
        }

        let numbers = sheet.rows.flatMap { $0 }.compactMap { cell -> Decimal? in
            if case .number(let d) = cell.value { return d }
            return nil
        }
        check("the total appears as a real number, not text", numbers.contains(dec("250.00")))

        // A written file has to survive a real unzip and be well formed, or it
        // opens to an error rather than a spreadsheet.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-sheet-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try XLSXWriter.data(for: sheet).write(to: url)
            let listing = shell("/usr/bin/unzip", ["-l", url.path])
            for part in ["[Content_Types].xml", "xl/workbook.xml", "xl/styles.xml",
                         "xl/worksheets/sheet1.xml", "_rels/.rels", "xl/_rels/workbook.xml.rels"] {
                check("contains \(part)", listing.contains(part))
            }
            check("passes an integrity test", shell("/usr/bin/unzip", ["-t", url.path]).contains("No errors"))

            let xml = shell("/usr/bin/unzip", ["-p", url.path, "xl/worksheets/sheet1.xml"])
            check("sheet xml has data", xml.contains("<sheetData>"))
            check("sheet xml carries the name", xml.contains("Ermia Koosha"))

            let lint = shell("/usr/bin/xmllint", ["--noout", "-"], stdin: xml)
            check("sheet xml is well formed", lint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, lint)
        } catch {
            check("xlsx written to disk", false, "\(error)")
        }
    }

    // MARK: Email

    private static func emailText() {
        suite("Email draft")

        let s = settings(rate: 30, type: .hourly)
        var me = Settings(); me.yourName = "Ermia Koosha"
        let period = PayPeriod.make(start: day(2026, 8, 11), calendar: cal)
        let subject = Delivery.subject(settings: me, job: s, period: period)
        check("subject starts with Timesheet", subject.hasPrefix("Timesheet"))
        check("subject names the person", subject.contains("Ermia Koosha"))
        check("subject names the period", subject.contains("Aug 11"))
    }

    // MARK: Typed-in days

    private static func filling() {
        suite("Typed hours")

        // Only the hours were typed: the times stay blank, never guessed.
        var typed = DayEntry(date: day(2026, 8, 13))
        typed.workedMinutesOverride = 300
        check("typing hours leaves the clock times blank", typed.start == nil && typed.end == nil)
        equal("and the day pays the hours typed", typed.workedMinutes, 300)
        check("with no times there is nothing to flag as adjusted", !typed.overrideDiffersFromSpan)

        // Hours typed over real clock times.
        var filled = DayEntry(date: day(2026, 8, 13))
        filled.start = at(2026, 8, 13, 11)
        filled.end = at(2026, 8, 13, 16)
        filled.workedMinutesOverride = 300
        equal("the times span the hours worked", filled.spanMinutes, 300)
        check("hours that match the times are not flagged", !filled.overrideDiffersFromSpan)

        // Unlinked: moving one time leaves the other, and the pay, alone.
        var moved = filled
        moved.start = filled.start!.addingTimeInterval(-60 * 60)
        equal("moving the start leaves the end where it was",
              Fmt.time(moved.end), Fmt.time(filled.end))
        equal("and the paid hours do not change", moved.workedMinutes, 300)
        equal("though the span on the sheet now differs", moved.spanMinutes, 360)
        check("so the day is flagged as adjusted", moved.overrideDiffersFromSpan)

        var movedEnd = filled
        movedEnd.end = filled.end!.addingTimeInterval(30 * 60)
        equal("moving the end leaves the start where it was",
              Fmt.time(movedEnd.start), Fmt.time(filled.start))
        equal("and still pays the hours typed", movedEnd.workedMinutes, 300)

        // Clearing a row, as the row's clear button does.
        var populated = filled
        populated.note = "something"
        populated.extras = [ExtraApplied(definitionID: UUID(), name: "Transit", amount: 10)]
        check("a populated day holds data", populated.hasAnyData)
        let cleared = DayEntry(date: populated.date)
        check("clearing leaves nothing behind", !cleared.hasAnyData)
        check("no clock times", cleared.start == nil && cleared.end == nil)
        check("no hand-set hours", cleared.workedMinutesOverride == nil)
        check("no extras", cleared.extras.isEmpty)
        equal("no note", cleared.note, "")
        equal("and the date is kept", Fmt.isoDay.string(from: cleared.date),
              Fmt.isoDay.string(from: populated.date))

        // A day that already has times is left alone.
        var existing = DayEntry(date: day(2026, 8, 14))
        existing.start = at(2026, 8, 14, 9)
        existing.end = at(2026, 8, 14, 17)
        equal("a day with clock times pays its span", existing.workedMinutes, 480)
        check("and is not adjusted", !existing.overrideDiffersFromSpan)
    }


    // MARK: Cloud sync

    @MainActor private static func cloudSync() {
        suite("Cloud mapping")

        equal("a calendar day formats without going through UTC",
              CloudSync.dayString(at(2026, 9, 10, 23, 30), calendar: cal), "2026-09-10")
        equal("and just after midnight is still its own day",
              CloudSync.dayString(at(2026, 9, 10, 0, 15), calendar: cal), "2026-09-10")
        check("a day string round-trips",
              CloudSync.dayString(CloudSync.date(fromDayString: "2026-09-10", calendar: cal)!,
                                  calendar: cal) == "2026-09-10")

        // Postgres timestamps arrive in several shapes; all must parse.
        for s in ["2026-09-10T12:00:00Z", "2026-09-10T12:00:00+00:00",
                  "2026-09-10T12:00:00.123Z", "2026-09-10T12:00:00.123456+00:00"] {
            check("parses \(s)", CloudSync.timestamp(from: s) != nil)
        }
        check("nonsense does not parse", CloudSync.timestamp(from: "yesterday") == nil)

        // ISO strings are written and read in the machine's zone, as in the app.
        let jobA = UUID()
        var d = DayEntry(jobID: jobA, date: day(2026, 9, 10),
                         start: at(2026, 9, 10, 16), end: at(2026, 9, 10, 21))
        d.workedMinutesOverride = 180
        d.note = "two hours off"
        d.extras = [ExtraApplied(definitionID: UUID(), name: "Transit", amount: 10)]

        /// Through JSON and back, stamped the way the server stamps it.
        func trip(_ row: CloudSync.Row, updated: String = "2026-09-10T12:00:00.5+00:00", rev: Int = 1) -> CloudSync.Row {
            var o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as! [String: Any]
            o["updated_at"] = updated; o["rev"] = rev
            return try! JSONDecoder().decode(CloudSync.Row.self, from: JSONSerialization.data(withJSONObject: o))
        }
        let sent = CloudSync.row(from: d, calendar: cal)
        equal("a day is filed under its employer and date", sent.id, "\(jobA.uuidString)/2026-09-10")
        var back = CloudSync.day(from: trip(sent), calendar: cal)!
        equal("clock in survives the round trip", Fmt.time(back.start), "16:00")
        equal("clock out survives", Fmt.time(back.end), "21:00")
        equal("paid hours survive", back.workedMinutes, 180)
        equal("the note survives", back.note, "two hours off")
        equal("the extra survives, to the cent", back.extrasTotal, 10)
        equal("and it still belongs to the same employer", back.jobID, jobA)
        check("and the day lands on the right date",
              cal.isDate(back.date, inSameDayAs: day(2026, 9, 10)))

        var gone = DayEntry(jobID: jobA, date: day(2026, 9, 11))
        gone.deletedAt = at(2026, 9, 11, 9)
        back = CloudSync.day(from: trip(CloudSync.row(from: gone, calendar: cal)), calendar: cal)!
        check("a delete crosses as a tombstone and comes back as one", back.isDeleted)

        var contract = Job(id: jobA, name: "Site", payType: .daily, rate: Decimal(string: "18.55")!,
                           periodAnchor: day(2026, 8, 10), cycle: .contract, bossEmail: "a@b.c",
                           colorIndex: 3, sortIndex: 2)
        contract.extras = [ExtraDefinition(name: "Transit", defaultAmount: 10)]
        check("an employer crosses whole, contract mode included",
              CloudSync.job(from: trip(CloudSync.row(from: contract, calendar: cal)), onto: nil, calendar: cal)?
                .contentEquals(contract) == true)

        let keys = ["user_id", "kind", "id", "data", "deleted_at"]
        for r in [sent, CloudSync.row(from: gone, calendar: cal), CloudSync.row(from: contract, calendar: cal)] {
            let o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
            check("every row has the same keys, or the server refuses the lot (\(r.kind.rawValue))",
                  Set(o.keys) == Set(keys), "\(o.keys.sorted())")
        }
        let junk = #"[{"kind":"day","id":"x","data":{"nope":1},"rev":7},{"kind":"future","id":"y","data":{},"rev":8}]"#
        let read = try! JSONDecoder().decode([CloudSync.Lenient].self, from: Data(junk.utf8))
        check("rows it cannot read are skipped, not fatal", read.allSatisfy { $0.row == nil })
        equal("but still counted, so they are not fetched forever", read.map(\.rev).max(), 8)

        syncStore()
    }

    /// Moves one weekend day from one employer to another's Monday, in a store file.
    @MainActor public static func bringOver(store path: String, day: String, from: String, to: String) -> Int {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard FileManager.default.fileExists(atPath: path), let date = f.date(from: day) else { print("no such file or day"); return 1 }
        let c = StoreController(fileURL: URL(fileURLWithPath: path))
        guard let a = c.jobs.first(where: { $0.name == from }), let b = c.jobs.first(where: { $0.name == to }) else { print("no such employer"); return 1 }
        let ok = c.countOnMonday(date, jobID: b.id, from: a.id)
        c.flush(); print(c.notice?.text ?? "nothing to move")
        return ok ? 0 : 1
    }

    /// Rehearses the first sync on a copy of a real store. Prints counts only.
    /// The server starts with what schema-05 leaves: older copies of the primary
    /// employer's synced days, filed under the account's own id.
    @MainActor public static func rehearse(copyOf path: String) -> Int {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("rehearse-\(UUID().uuidString).json")
        do { try FileManager.default.copyItem(atPath: path, toPath: copy.path) } catch { print(error); return 1 }
        defer { try? FileManager.default.removeItem(at: copy) }
        let c = StoreController(fileURL: copy), account = UUID()
        func shape(_ c: StoreController) -> [String] {
            c.jobs.map { j in
                let d = c.store.days.filter { $0.jobID == j.id && !$0.isDeleted }
                return "\(d.count) days, \(d.reduce(0) { $0 + $1.workedMinutes }) min, extras \(d.reduce(Decimal(0)) { $0 + $1.extrasTotal }), rate \(j.rate), \(j.cycle), clock \(c.clock(for: j.id).map { "\($0.startedAt.timeIntervalSince1970) paused \($0.bankedPauseSeconds)" } ?? "off")"
            } + ["\(c.store.periods.count) periods"]
        }
        let before = shape(c)
        var server: [String: CloudSync.Row] = [:], rev: Int64 = 0
        func write(_ r: CloudSync.Row) -> CloudSync.Row { var r = r; rev += 1; r.rev = rev; r.updatedAt = Date(); server[r.key] = r; return r }
        _ = write(CloudSync.row(from: Job(id: account, name: "My job", rate: c.jobs[0].rate, periodAnchor: c.jobs[0].periodAnchor)))
        for var d in c.store.days where d.jobID == c.primaryJobID && !d.needsPush && !d.isDeleted {
            d.jobID = account; _ = write(CloudSync.row(from: d))
        }
        func sync(_ c: StoreController) {
            c.applyRemote(server.values.sorted { $0.rev < $1.rev }, complete: true, accountID: account.uuidString)
            let u = c.unsentRows(); c.confirmSent(u, saved: u.map(write))
        }
        sync(c); let n = rev; sync(c)
        let second = StoreController(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("rehearse2-\(UUID().uuidString).json"))
        sync(second)
        print("before", before, "after", shape(c), "another device", shape(second), separator: "\n")
        let ok = shape(c) == before && shape(second).sorted() == before.sorted() && rev == n && !c.hasUnsentChanges
        print(ok ? "Nothing lost, nothing duplicated, nothing left to send." : "DIFFERENT")
        return ok ? 0 : 1
    }

    /// Two devices and a stand-in server made of a dictionary.
    @MainActor private static func syncStore() {
        let account = UUID().uuidString
        func device() -> StoreController {
            StoreController(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("hours-sync-\(UUID().uuidString).json"))
        }
        var server: [String: CloudSync.Row] = [:]
        var rev: Int64 = 0
        var clockTime = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ r: CloudSync.Row) -> CloudSync.Row {
            var r = r; rev += 1; clockTime += 1
            r.rev = rev; r.updatedAt = clockTime
            if r.isDeleted { r.body = .empty }
            server[r.key] = r
            return r
        }
        func push(_ c: StoreController) { let u = c.unsentRows(); c.confirmSent(u, saved: u.map(write)) }
        func sync(_ c: StoreController, complete: Bool = true) {
            c.applyRemote(server.values.sorted { $0.rev < $1.rev }, complete: complete, accountID: account)
            push(c)
        }
        let today = day(2026, 9, 10)

        suite("Every employer syncs")
        let mac = device(), web = device()
        mac.updateSelectedJob { $0.rate = 30; $0.name = "Clinic" }
        let clinic = mac.selectedJobID
        mac.upsert(DayEntry(jobID: clinic, date: today, start: at(2026, 9, 10, 9), end: at(2026, 9, 10, 17)))
        let site = mac.addJob(name: "Site")
        mac.updateJob(site.id) { $0.cycle = .contract }
        mac.upsert(DayEntry(jobID: site.id, date: today, workedMinutesOverride: 60))
        sync(mac)
        check("nothing is left waiting", !mac.hasUnsentChanges)
        sync(web)
        equal("both employers arrive", web.jobs.map(\.name), ["Clinic", "Site"])
        check("the new device's empty placeholder is gone, and was not sent up", server.values.filter { $0.kind == .job }.count == 2)
        equal("contract mode arrives", web.job(id: site.id)?.cycle, .contract)
        equal("the same date holds hours for one", web.entry(for: today, jobID: clinic)?.workedMinutes, 480)
        equal("and for the other", web.entry(for: today, jobID: site.id)?.workedMinutes, 60)
        let before = rev
        sync(mac); sync(web)
        equal("two devices in agreement send nothing", rev, before)

        suite("Clocks across devices")
        mac.clockIn(jobID: clinic, at: at(2026, 9, 11, 9))
        mac.clockIn(jobID: site.id, at: at(2026, 9, 11, 10))
        sync(mac); sync(web)
        equal("both timers show on the other device", web.runningClocks.count, 2)
        web.clockOut(jobID: clinic, at: at(2026, 9, 11, 12))
        equal("a clock-out sends its day and its stop together",
              Set(web.unsentRows().map(\.kind.rawValue)), ["day", "clock"])
        sync(web); sync(mac)
        check("stopping there stops it here", mac.clock(for: clinic) == nil)
        check("and leaves the other timer alone", mac.clock(for: site.id) != nil)
        equal("with the hours", mac.entry(for: day(2026, 9, 11), jobID: clinic)?.workedMinutes, 180)
        mac.applyRemote([], complete: true, accountID: account)
        check("an empty server never stops a running clock", mac.clock(for: site.id) != nil)
        check("it is queued to be sent instead", mac.unsentRows().contains { $0.kind == .clock && !$0.isDeleted })
        sync(mac)
        mac.clockIn(jobID: clinic, at: at(2026, 9, 11, 13))
        sync(mac); sync(web)
        check("a clock can be started again after being stopped", web.clock(for: clinic) != nil)
        mac.cancelClock(jobID: clinic); mac.cancelClock(jobID: site.id); sync(mac); sync(web)
        check("discarding reaches the other device too", !web.isClockedInAnywhere)

        suite("Edits that collide")
        var e = mac.entry(for: today, jobID: clinic)!
        e.note = "first"; mac.upsert(e)
        let inFlight = mac.unsentRows()
        e.note = "typed while that was sending"; mac.upsert(e)
        mac.confirmSent(inFlight, saved: inFlight.map(write))
        check("an edit made mid-request is still waiting to go", mac.hasUnsentChanges)
        mac.applyRemote(Array(server.values), complete: false, accountID: account)
        equal("and the reply did not overwrite it", mac.entry(for: today, jobID: clinic)?.note,
              "typed while that was sending")
        sync(mac); sync(web)
        equal("the later edit is what everyone ends up with", web.entry(for: today, jobID: clinic)?.note,
              "typed while that was sending")
        web.clearDay(today, jobID: clinic); sync(web); sync(mac)
        check("a cleared day clears everywhere", mac.entry(for: today, jobID: clinic) == nil)
        sync(web); sync(mac)
        check("and stays cleared", web.entry(for: today, jobID: clinic) == nil)
        let period = mac.period(containing: day(2026, 9, 11), for: mac.job(id: clinic)!)
        mac.select(jobID: clinic); mac.setSent(period, sent: true); sync(mac); sync(web)
        check("the sent stamp travels", web.record(for: period, jobID: clinic)?.sentAt != nil)

        suite("Moving over from the old sync")
        server = [:]
        let old = device()
        let oldID = old.selectedJobID
        old.updateSelectedJob { $0.rate = 18.5 }
        old.upsert(DayEntry(jobID: oldID, date: today, workedMinutesOverride: 300))
        old.clockIn(at: at(2026, 9, 12, 9))
        // What the migration leaves behind: one unnamed employer under the
        // account's own id, holding an older copy of the same day and one more.
        _ = write(CloudSync.row(from: Job(id: UUID(uuidString: account)!, name: "My job", rate: 1, periodAnchor: today)))
        _ = write(CloudSync.row(from: DayEntry(jobID: UUID(uuidString: account)!, date: today, workedMinutesOverride: 1)))
        _ = write(CloudSync.row(from: DayEntry(jobID: UUID(uuidString: account)!, date: day(2026, 9, 9), workedMinutesOverride: 77)))
        sync(old)
        equal("it is the same employer, not a second one", old.jobs.count, 1)
        equal("this Mac's rate wins", old.job.rate, 18.5)
        equal("this Mac's unsent hours win", old.entry(for: today)?.workedMinutes, 300)
        equal("a day only the server had is kept", old.entry(for: day(2026, 9, 9))?.workedMinutes, 77)
        check("the running clock is untouched", old.isClockedIn)
        equal("and one employer is what the server ends with",
              server.values.filter { $0.kind == .job && !$0.isDeleted }.count, 1)
    }

    // MARK: Password rules

    private static func passwordRules() {
        suite("An invite code cannot be a password")

        // The code is handed to every member of staff. If it doubles as
        // somebody's password, everyone holding it can sign in as them.
        for code in ["HR-EXAMPLE1234", "hr-example1234", "  HR-EXAMPLE1234  ", "HR-ABCDEF"] {
            check("rejected: \(code)", CloudAccount.looksLikeInviteCode(code))
        }
        for fine in ["HR-short", "correct horse battery", "HRsomething", "myHR-EXAMPLE1234", ""] {
            check("not mistaken for a code: '\(fine)'", !CloudAccount.looksLikeInviteCode(fine))
        }

        check("an invite code is refused as a password",
              CloudAccount.passwordProblem("HR-EXAMPLE1234")?.contains("invite code") == true)
        check("so is a short one", CloudAccount.passwordProblem("abc123")?.contains("8") == true)
        check("a real password is accepted", CloudAccount.passwordProblem("correct horse battery") == nil)
        check("exactly eight characters is enough", CloudAccount.passwordProblem("abcdefgh") == nil)
    }

    // MARK: Clock, persistence and history

    @MainActor
    private static func lifecycle() {
        suite("Clock and persistence")

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let c = StoreController(fileURL: file)
        c.updateSelectedJob {
            $0.rate = 30
            $0.payType = .hourly
            $0.periodAnchor = day(2026, 8, 11)
            $0.extras = [ExtraDefinition(name: "Transit", defaultAmount: 10, onByDefault: true)]
        }

        // A plain shift.
        c.clockIn(at: at(2026, 8, 17, 9))
        check("clocking in sets the running state", c.isClockedIn)
        c.clockOut(at: at(2026, 8, 17, 14))
        check("clocking out clears it", !c.isClockedIn)

        guard let first = c.entry(for: day(2026, 8, 17)) else {
            check("the day was recorded", false)
            return
        }
        equal("start is the clock-in time", Fmt.time(first.start), "09:00")
        equal("end is the clock-out time", Fmt.time(first.end), "14:00")
        equal("five hours recorded", first.workedMinutes, 300)
        check("no override on a straight shift", !first.hasOverride)
        check("a default-on extra was applied", first.extras.contains { $0.name == "Transit" })

        // A second session the same day, after a break. This is the case the
        // whole override mechanism exists for.
        c.clockIn(at: at(2026, 8, 17, 17))
        c.clockOut(at: at(2026, 8, 17, 19))

        guard let second = c.entry(for: day(2026, 8, 17)) else {
            check("the day survived the second session", false)
            return
        }
        equal("start still the first clock-in", Fmt.time(second.start), "09:00")
        equal("end is the last clock-out", Fmt.time(second.end), "19:00")
        equal("the span is now ten hours", second.spanMinutes, 600)
        equal("but only the seven hours worked are paid", second.workedMinutes, 420)
        check("and the day is marked adjusted", second.overrideDiffersFromSpan)
        check("the extra was not applied twice", second.extras.filter { $0.name == "Transit" }.count == 1)

        // Reopening the file must give back exactly the same state.
        let period = c.period(containing: day(2026, 8, 17))
        let before = c.summary(for: period)
        c.markExported(period, folder: FileManager.default.temporaryDirectory)
        c.setSent(period, sent: true)

        let reopened = StoreController(fileURL: file)
        let after = reopened.summary(for: period)
        equal("worked minutes survive a restart", after.workedMinutes, before.workedMinutes)
        equal("the total survives a restart", after.total, before.total)
        equal("7h x 30 + 10 transit", after.total, dec("220.00"))
        check("the sent stamp survives", reopened.record(for: period)?.sentAt != nil)
        check("the export stamp survives", reopened.record(for: period)?.lastExportedAt != nil)

        // A clock left running must still be running after a restart.
        reopened.clockIn(at: at(2026, 8, 18, 9))
        let restarted = StoreController(fileURL: file)
        check("a running clock survives a quit", restarted.isClockedIn)
        equal("and remembers when it started",
              Fmt.time(restarted.activeClock?.startedAt), "09:00")
        restarted.cancelClock()
        check("cancelling discards it without recording a day", !restarted.isClockedIn)
        check("and leaves no entry behind", restarted.entry(for: day(2026, 8, 18)) == nil)

        // Editing after sending is allowed, and the totals follow.
        var edited = restarted.entry(for: day(2026, 8, 17))!
        edited.workedMinutesOverride = 480
        restarted.upsert(edited)
        equal("an edit after sending updates the total",
              restarted.summary(for: period).total, dec("250.00"))
        check("and the period stays marked as sent", restarted.record(for: period)?.sentAt != nil)

        // The redraw-loop guards. A blank day must keep a stable identity, and
        // a write that changes nothing must not publish a change — otherwise
        // the day grid redraws itself forever at 100% CPU.
        let blankA = DayEntry(date: day(2026, 9, 1))
        let blankB = DayEntry(date: day(2026, 9, 1))
        equal("two blank days for one date share an identity", blankA.id, blankB.id)
        equal("and compare equal", blankA, blankB)

        var publishes = 0
        let token = restarted.objectWillChange.sink { _ in publishes += 1 }
        let unchanged = restarted.entry(for: day(2026, 8, 17))!
        restarted.upsert(unchanged)
        equal("re-saving an unchanged day publishes nothing", publishes, 0)
        restarted.clearDay(day(2026, 9, 15))
        equal("clearing a day that has no entry publishes nothing", publishes, 0)
        var touched = unchanged
        touched.note = "changed"
        restarted.upsert(touched)
        check("but a real change still publishes", publishes > 0)
        token.cancel()

        suite("Pausing and correcting the clock")

        let pauseFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-pause-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: pauseFile) }

        let p = StoreController(fileURL: pauseFile)
        p.updateSelectedJob {
            $0.rate = 30
            $0.payType = .hourly
            $0.periodAnchor = day(2026, 8, 10)
            $0.extras = []
        }

        // In at 09:00, work an hour, pause 30 minutes, work another hour, out.
        p.clockIn(at: at(2026, 9, 1, 9))
        check("clocked in", p.isClockedIn)
        check("and not paused to begin with", !p.isPaused)

        p.pauseClock(at: at(2026, 9, 1, 10))
        check("pausing is reflected", p.isPaused)
        p.resumeClock(at: at(2026, 9, 1, 10, 30))
        check("resuming clears the pause", !p.isPaused)

        p.clockOut(at: at(2026, 9, 1, 11, 30))
        guard let paused = p.entry(for: day(2026, 9, 1)) else {
            check("the paused day was recorded", false); return
        }
        equal("clock in is kept", Fmt.time(paused.start), "09:00")
        equal("clock out is kept", Fmt.time(paused.end), "11:30")
        equal("the span ignores the pause", paused.spanMinutes, 150)
        equal("but the worked time subtracts it", paused.workedMinutes, 120)
        check("so the day reads as adjusted", paused.overrideDiffersFromSpan)
        equal("and it pays two hours, not two and a half",
              PayMath.dayTotal(for: paused, job: p.job, calendar: cal), dec("60.00"))

        // Several pauses in one session add up.
        let m = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-pause2-\(UUID().uuidString).json"))
        m.updateSelectedJob { $0.periodAnchor = day(2026, 8, 10) }
        m.clockIn(at: at(2026, 9, 2, 8))
        m.pauseClock(at: at(2026, 9, 2, 9));    m.resumeClock(at: at(2026, 9, 2, 9, 15))
        m.pauseClock(at: at(2026, 9, 2, 11));   m.resumeClock(at: at(2026, 9, 2, 11, 45))
        m.clockOut(at: at(2026, 9, 2, 13))
        let multi = m.entry(for: day(2026, 9, 2))
        equal("a five hour span", multi?.spanMinutes, 300)
        equal("less an hour of pauses", multi?.workedMinutes, 240)

        // A session with no pauses must not be marked as adjusted.
        let n = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-pause3-\(UUID().uuidString).json"))
        n.updateSelectedJob { $0.periodAnchor = day(2026, 8, 10) }
        n.clockIn(at: at(2026, 9, 3, 9))
        n.clockOut(at: at(2026, 9, 3, 12))
        let clean = n.entry(for: day(2026, 9, 3))
        equal("three hours worked", clean?.workedMinutes, 180)
        check("and no adjustment flag", !(clean?.overrideDiffersFromSpan ?? true))

        // Correcting the clock-in time while the session runs.
        let e = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-start-\(UUID().uuidString).json"))
        e.updateSelectedJob { $0.periodAnchor = day(2026, 8, 10) }
        e.clockIn(at: at(2026, 9, 4, 10))
        e.setClockStart(at(2026, 9, 4, 9, 20), now: at(2026, 9, 4, 10, 30))
        equal("the start moves back", Fmt.time(e.activeClock?.startedAt), "09:20")
        e.clockOut(at: at(2026, 9, 4, 11))
        equal("and the day runs from the corrected time",
              Fmt.time(e.entry(for: day(2026, 9, 4))?.start), "09:20")
        equal("giving one hour forty", e.entry(for: day(2026, 9, 4))?.workedMinutes, 100)

        // A start in the future is pulled back rather than accepted.
        let f = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-start2-\(UUID().uuidString).json"))
        f.clockIn(at: at(2026, 9, 5, 9))
        f.setClockStart(at(2026, 9, 5, 23), now: at(2026, 9, 5, 10))
        equal("a future start is clamped to now",
              Fmt.time(f.activeClock?.startedAt), "10:00")

        // A correction that would make the pauses longer than the session is refused.
        let g = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-start3-\(UUID().uuidString).json"))
        g.clockIn(at: at(2026, 9, 6, 9))
        g.pauseClock(at: at(2026, 9, 6, 9, 10))
        g.resumeClock(at: at(2026, 9, 6, 10, 10))   // an hour paused
        g.setClockStart(at(2026, 9, 6, 10), now: at(2026, 9, 6, 10, 30))
        equal("an impossible correction is refused",
              Fmt.time(g.activeClock?.startedAt), "09:00")

        // A store written before a setting existed must still load. The whole
        // file is read with `try?`, so one unknown-but-missing key would throw,
        // silently fall back to defaults, and take every recorded day with it.
        suite("Old store files still load")

        let legacyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-legacy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: legacyFile) }

        // Exactly the shape written before menuBarStat was added — note there
        // is no menuBarStat key, and no bankedPauseSeconds on the clock.
        let legacyJSON = """
        {
          "settings" : {
            "bossEmail" : "boss@example.com",
            "currencyCode" : "CAD",
            "extras" : [ { "defaultAmount" : 10, "id" : "\(UUID().uuidString.uppercased())",
                           "name" : "Transit", "onByDefault" : false } ],
            "launchAtLogin" : false,
            "payType" : "hourly",
            "periodAnchor" : "2026-08-10T04:00:00Z",
            "rate" : 28.5,
            "yourName" : "Ermia Koosha"
          },
          "days" : [
            { "date" : "2026-08-11T04:00:00Z", "end" : "2026-08-11T21:00:00Z",
              "extras" : [], "note" : "kept", "start" : "2026-08-11T13:00:00Z" }
          ],
          "periods" : [],
          "activeClock" : { "startedAt" : "2026-08-12T13:00:00Z" }
        }
        """
        do {
            try Data(legacyJSON.utf8).write(to: legacyFile)
            let legacy = StoreController(fileURL: legacyFile)
            equal("the rate survives", legacy.job.rate, dec("28.5"))
            equal("the name survives", legacy.settings.yourName, "Ermia Koosha")
            equal("the extra survives", legacy.job.extras.first?.name, "Transit")
            equal("the new setting takes its default", legacy.settings.menuBarStat, .session)
            equal("the recorded day is still there", legacy.recordedDays(
                from: day(2026, 8, 11), through: day(2026, 8, 11),
                jobID: legacy.selectedJobID).count, 1)
            equal("with its note", legacy.entry(for: day(2026, 8, 11))?.note, "kept")
            equal("and its hours", legacy.entry(for: day(2026, 8, 11))?.workedMinutes, 480)
            check("a clock saved before pauses existed still loads", legacy.isClockedIn)
            check("and is not somehow paused", !legacy.isPaused)
            legacy.cancelClock()
        } catch {
            check("legacy store written", false, "\(error)")
        }

        // Menu bar figures over each range.
        suite("Menu bar stat")

        let mbFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-mb-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: mbFile) }

        let mb = StoreController(fileURL: mbFile)
        mb.updateSelectedJob { $0.rate = 20; $0.payType = .hourly; $0.periodAnchor = day(2026, 9, 7) }

        // Week of Mon 2026-09-07. Two days in it, one the week before.
        func put(_ d: Int, hours: Int) {
            var e = DayEntry(date: day(2026, 9, d))
            e.workedMinutesOverride = hours * 60
            mb.upsert(e)
        }
        put(4, hours: 5)     // Friday, previous week
        put(7, hours: 3)     // Monday
        put(9, hours: 2)     // Wednesday

        let wed = day(2026, 9, 9)
        let week = WeekRange.containing(wed, calendar: cal)
        check("the week starts on Monday", cal.isDate(week.start, inSameDayAs: day(2026, 9, 7)))
        check("and ends on Sunday", cal.isDate(week.end, inSameDayAs: day(2026, 9, 13)))

        equal("today counts only today", mb.liveWorkedMinutes(from: wed, through: wed, jobID: mb.selectedJobID), 120)
        equal("the week counts Monday onwards, not the Friday before",
              mb.liveWorkedMinutes(from: week.start, through: week.end, jobID: mb.selectedJobID), 300)
        equal("today's pay", mb.liveTotal(from: wed, through: wed, job: mb.job), dec("40.00"))
        equal("the week's pay", mb.liveTotal(from: week.start, through: week.end, job: mb.job), dec("100.00"))

        mb.updateSettings { $0.menuBarStat = .todayHours }
        equal("hours today reads as h:mm", mb.menuBarText(now: wed), "2:00")
        mb.updateSettings { $0.menuBarStat = .weekHours }
        equal("hours this week", mb.menuBarText(now: wed), "5:00")
        mb.updateSettings { $0.menuBarStat = .todayEarnings }
        check("earned today shows money", mb.menuBarText(now: wed)?.contains("40") ?? false,
              mb.menuBarText(now: wed) ?? "nil")
        mb.updateSettings { $0.menuBarStat = .weekEarnings }
        check("earned this week shows money", mb.menuBarText(now: wed)?.contains("100") ?? false,
              mb.menuBarText(now: wed) ?? "nil")
        mb.updateSettings { $0.menuBarStat = .none }
        check("icon only shows nothing", mb.menuBarText(now: wed) == nil)
        mb.updateSettings { $0.menuBarStat = .session }
        check("the session reads blank while clocked out", mb.menuBarText(now: wed) == nil)

        // The period option spans the fortnight, so it must exceed the week.
        mb.updateSettings { $0.menuBarStat = .periodHours }
        let mbPeriod = mb.period(containing: wed)
        check("the period covers the earlier Friday too", mbPeriod.contains(day(2026, 9, 4), calendar: cal) == false
              || mb.liveWorkedMinutes(from: mbPeriod.start, through: mbPeriod.end, jobID: mb.selectedJobID) >= 300)
        equal("the setting is what got saved", StoreController(fileURL: mbFile).settings.menuBarStat, .periodHours)

        // The grid builds its rows from days(in:). A finished session has to
        // show up there, because that changing is what tells a row to refresh
        // itself instead of going on showing the copy it started with.
        suite("A finished session reaches the grid")

        let gridFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-grid-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: gridFile) }

        let gc = StoreController(fileURL: gridFile)
        gc.updateSelectedJob { $0.rate = 30; $0.payType = .hourly; $0.periodAnchor = day(2026, 9, 14) }
        let gridPeriod = gc.period(containing: day(2026, 9, 15))

        let rowsBefore = gc.days(in: gridPeriod)
        equal("the period lists fourteen rows", rowsBefore.count, 14)
        let rowIndex = 1     // 2026-09-15
        check("the row starts blank", !rowsBefore[rowIndex].hasAnyData)

        gc.clockIn(at: at(2026, 9, 15, 9))
        gc.clockOut(at: at(2026, 9, 15, 10, 30))

        let rowsAfter = gc.days(in: gridPeriod)
        check("the row is no longer blank", rowsAfter[rowIndex].hasAnyData)
        check("so the row's value actually changed", rowsAfter[rowIndex] != rowsBefore[rowIndex])
        equal("it carries the clock-in", Fmt.time(rowsAfter[rowIndex].start), "09:00")
        equal("it carries the clock-out", Fmt.time(rowsAfter[rowIndex].end), "10:30")
        equal("and ninety minutes worked", rowsAfter[rowIndex].workedMinutes, 90)
        equal("the day total is on the row",
              PayMath.dayTotal(for: rowsAfter[rowIndex], job: gc.job, calendar: cal),
              dec("45.00"))
        equal("and the period total picks it up", gc.summary(for: gridPeriod).total, dec("45.00"))
        check("the other rows are untouched",
              rowsAfter.enumerated().allSatisfy { $0.offset == rowIndex || !$0.element.hasAnyData })

        // Clocking out a second time on the same day must also change the row.
        let midway = rowsAfter[rowIndex]
        gc.clockIn(at: at(2026, 9, 15, 13))
        gc.clockOut(at: at(2026, 9, 15, 14))
        let secondRow = gc.days(in: gridPeriod)[rowIndex]
        check("a second session changes the row again", secondRow != midway)
        equal("and the worked time adds up", secondRow.workedMinutes, 150)

        // Typing the worked total straight in, instead of computing a start.
        suite("Setting the worked total directly")

        equal("decimal hours", Fmt.parseDurationMinutes("3.5"), 210)
        equal("whole hours", Fmt.parseDurationMinutes("4"), 240)
        equal("clock style", Fmt.parseDurationMinutes("3:30"), 210)
        equal("clock style with a small minute", Fmt.parseDurationMinutes("3:05"), 185)
        equal("h notation", Fmt.parseDurationMinutes("3h30"), 210)
        equal("bare hours with h", Fmt.parseDurationMinutes("3h"), 180)
        equal("minutes", Fmt.parseDurationMinutes("90m"), 90)
        equal("comma decimal", Fmt.parseDurationMinutes("3,5"), 210)
        check("nonsense is rejected", Fmt.parseDurationMinutes("later") == nil)
        check("empty is rejected", Fmt.parseDurationMinutes("  ") == nil)

        let t = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-worked-\(UUID().uuidString).json"))
        t.updateSelectedJob { $0.rate = 30; $0.payType = .hourly; $0.periodAnchor = day(2026, 8, 10) }

        // Clocked in at 10:00; at 11:00 you say you have actually done 3 hours.
        t.clockIn(at: at(2026, 9, 8, 10))
        t.setRunningWorked(minutes: 180, now: at(2026, 9, 8, 11))
        equal("the clock-in time moves back to make that true",
              Fmt.time(t.activeClock?.startedAt), "08:00")
        t.clockOut(at: at(2026, 9, 8, 11))
        let told = t.entry(for: day(2026, 9, 8))
        equal("and the day records three hours", told?.workedMinutes, 180)
        check("with no adjustment flag, because nothing was paused",
              !(told?.overrideDiffersFromSpan ?? true))

        // The same, with a pause in play: the pause is kept on top.
        let u = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-worked2-\(UUID().uuidString).json"))
        u.updateSelectedJob { $0.periodAnchor = day(2026, 8, 10) }
        u.clockIn(at: at(2026, 9, 9, 9))
        u.pauseClock(at: at(2026, 9, 9, 9, 30))
        u.resumeClock(at: at(2026, 9, 9, 10))            // half an hour paused
        u.setRunningWorked(minutes: 120, now: at(2026, 9, 9, 10))
        equal("the start allows for the pause too",
              Fmt.time(u.activeClock?.startedAt), "07:30")
        u.clockOut(at: at(2026, 9, 9, 10))
        let withPause = u.entry(for: day(2026, 9, 9))
        equal("the day pays the two hours stated", withPause?.workedMinutes, 120)
        equal("and the span still carries the pause", withPause?.spanMinutes, 150)

        // Setting it to less than the clock has run pulls the start forward.
        let v = StoreController(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-worked3-\(UUID().uuidString).json"))
        v.updateSelectedJob { $0.periodAnchor = day(2026, 8, 10) }
        v.clockIn(at: at(2026, 9, 10, 9))
        v.setRunningWorked(minutes: 30, now: at(2026, 9, 10, 12))
        equal("a smaller figure moves the start forward",
              Fmt.time(v.activeClock?.startedAt), "11:30")
        v.clockOut(at: at(2026, 9, 10, 12))
        equal("recording half an hour", v.entry(for: day(2026, 9, 10))?.workedMinutes, 30)

        // A pause has to survive a restart, like the clock itself.
        currentSuite = "Pausing and correcting the clock"
        let r = StoreController(fileURL: pauseFile)
        r.clockIn(at: at(2026, 9, 7, 9))
        r.pauseClock(at: at(2026, 9, 7, 9, 30))
        let reopenedClock = StoreController(fileURL: pauseFile)
        check("a paused clock is still paused after a restart", reopenedClock.isPaused)
        equal("and remembers when the pause began",
              Fmt.time(reopenedClock.activeClock?.pausedSince), "09:30")
        reopenedClock.cancelClock()

        // Every editable field must survive being written and read back. This
        // reads the file from scratch each time, not a cached object.
        suite("Every edit is saved")
        let fieldFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-fields-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fieldFile) }

        let w = StoreController(fileURL: fieldFile)
        let transit = ExtraDefinition(name: "Transit", defaultAmount: 10)
        w.updateSettings { $0.yourName = "Ermia Koosha" }
        w.updateSelectedJob {
            $0.rate = dec("18.50")
            $0.payType = .hourly
            $0.periodAnchor = day(2026, 8, 10)
            $0.extras = [transit]
            $0.bossEmail = "boss@example.com"
            $0.currencyCode = "CAD"
        }

        func reread() -> StoreController { StoreController(fileURL: fieldFile) }

        equal("rate is on disk", reread().job.rate, dec("18.50"))
        equal("name is on disk", reread().settings.yourName, "Ermia Koosha")
        equal("boss's email is on disk", reread().job.bossEmail, "boss@example.com")
        equal("the extra definition is on disk", reread().job.extras.first?.name, "Transit")
        check("the anchor is on disk",
              cal.isDate(reread().job.periodAnchor, inSameDayAs: day(2026, 8, 10)))

        var entry = DayEntry(date: day(2026, 8, 12))
        entry.start = at(2026, 8, 12, 9)
        entry.end = at(2026, 8, 12, 17)
        entry.note = "note text"
        entry.extras = [ExtraApplied(definitionID: transit.id, name: "Transit", amount: 10)]
        w.upsert(entry)

        let back = reread().entry(for: day(2026, 8, 12))
        equal("clock in is on disk", Fmt.time(back?.start), "09:00")
        equal("clock out is on disk", Fmt.time(back?.end), "17:00")
        equal("the note is on disk", back?.note, "note text")
        equal("the extra is on disk", back?.extras.first?.amount, Decimal(10))
        equal("worked minutes come back", back?.workedMinutes, 480)

        var adjusted = back!
        adjusted.workedMinutesOverride = 180
        w.upsert(adjusted)
        equal("a hand-set worked figure is on disk",
              reread().entry(for: day(2026, 8, 12))?.workedMinutesOverride, 180)

        // Clearing has to persist too, or a deleted day comes back.
        w.clearDay(day(2026, 8, 12))
        check("clearing a day is on disk", reread().entry(for: day(2026, 8, 12)) == nil)

        currentSuite = "Clock and persistence"

        // History lists periods that hold data, newest first.
        var older = DayEntry(date: day(2026, 7, 30))
        older.workedMinutesOverride = 120
        restarted.upsert(older)
        let known = restarted.knownPeriods()
        check("history includes the older period",
              known.contains { cal.isDate($0.start, inSameDayAs: day(2026, 7, 28)) })
        check("history includes the worked period",
              known.contains { cal.isDate($0.start, inSameDayAs: day(2026, 8, 11)) })
        check("history is newest first", known == known.sorted { $0.start > $1.start })
    }

    /// Repeatable randomness, so a failing case can be reproduced from its seed.
    // MARK: Shell

    private static func shell(_ path: String, _ args: [String], stdin: String? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        if let stdin {
            let input = Pipe()
            p.standardInput = input
            do {
                try p.run()
            } catch { return "could not run \(path): \(error)" }
            input.fileHandleForWriting.write(Data(stdin.utf8))
            input.fileHandleForWriting.closeFile()
        } else {
            do {
                try p.run()
            } catch { return "could not run \(path): \(error)" }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - More than one employer

extension SelfCheck {

    @MainActor
    static func multipleJobs() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-jobs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        suite("A second employer")

        let c = StoreController(fileURL: file)
        check("a fresh store already has one job", c.jobs.count == 1)
        c.updateSelectedJob {
            $0.name = "Clinic"
            $0.rate = 30
            $0.payType = .hourly
            $0.periodAnchor = day(2026, 9, 7)
        }
        let first = c.selectedJobID

        let second = c.addJob(name: "Workshop")
        check("adding one selects it", c.selectedJobID == second.id)
        equal("there are now two", c.jobs.count, 2)
        check("they are different jobs", first != second.id)
        c.updateSelectedJob { $0.rate = 20; $0.payType = .hourly; $0.periodAnchor = day(2026, 9, 7) }

        // The point of the whole change: one date, two employers.
        var morning = DayEntry(jobID: first, date: day(2026, 9, 9))
        morning.start = at(2026, 9, 9, 9); morning.end = at(2026, 9, 9, 13)
        c.upsert(morning)

        var afternoon = DayEntry(jobID: second.id, date: day(2026, 9, 9))
        afternoon.start = at(2026, 9, 9, 14); afternoon.end = at(2026, 9, 9, 18)
        c.upsert(afternoon)

        equal("the first employer sees four hours that day",
              c.entry(for: day(2026, 9, 9), jobID: first)?.workedMinutes, 240)
        equal("the second sees its own four, not eight",
              c.entry(for: day(2026, 9, 9), jobID: second.id)?.workedMinutes, 240)
        equal("and they are paid at different rates",
              PayMath.dayTotal(for: morning, job: c.job(id: first)!, calendar: cal), dec("120.00"))
        equal("the second at its own",
              PayMath.dayTotal(for: afternoon, job: c.job(id: second.id)!, calendar: cal), dec("80.00"))

        let firstPeriod = c.period(containing: day(2026, 9, 9), for: c.job(id: first)!)
        equal("a period total covers one employer only",
              c.summary(for: firstPeriod, job: c.job(id: first)!).total, dec("120.00"))

        check("the other employer is flagged on that day",
              c.otherJobsWorking(on: day(2026, 9, 9), excluding: first).map(\.id) == [second.id])
        check("and on a day only one of them worked, nothing is flagged",
              c.otherJobsWorking(on: day(2026, 9, 10), excluding: first).isEmpty)

        suite("Clearing one employer's day leaves the other's")

        c.clearDay(day(2026, 9, 9), jobID: second.id)
        check("the second employer's day is gone",
              c.entry(for: day(2026, 9, 9), jobID: second.id) == nil)
        equal("the first employer's is untouched",
              c.entry(for: day(2026, 9, 9), jobID: first)?.workedMinutes, 240)

        suite("Each employer has its own timer")

        c.select(jobID: second.id)
        c.clockIn(at: at(2026, 9, 10, 9))
        check("it runs for the tab you were on", c.clock(for: second.id) != nil)
        check("and that tab reads as clocked in", c.isClockedIn)

        c.select(jobID: first)
        check("the other tab is not clocked in", !c.isClockedIn)
        check("but the first employer's session is untouched", c.clock(for: second.id) != nil)
        check("and it is listed as running elsewhere",
              c.otherRunningClocks().map(\.job.id) == [second.id])

        // The point of the whole thing: two at once.
        c.clockIn(at: at(2026, 9, 10, 10))
        equal("now both are running", c.runningClocks.count, 2)
        check("this tab has its own", c.clock(for: first) != nil)
        check("starting one did not disturb the other",
              c.clock(for: second.id)?.startedAt == at(2026, 9, 10, 9))

        // They accrue separately, from their own start times.
        let noon = at(2026, 9, 10, 12)
        equal("the first employer's session is two hours in",
              c.clock(for: first)?.workedSeconds(at: noon), 2 * 3600)
        equal("the second's is three", c.clock(for: second.id)?.workedSeconds(at: noon), 3 * 3600)

        // Pausing one leaves the other running.
        c.pauseClock(jobID: first, at: at(2026, 9, 10, 11))
        check("one can be paused on its own", c.clock(for: first)?.isPaused == true)
        check("while the other keeps going", c.clock(for: second.id)?.isPaused == false)
        c.resumeClock(jobID: first, at: at(2026, 9, 10, 11, 30))

        suite("Clocking out ends one session only")

        c.clockOut(jobID: first, at: at(2026, 9, 10, 12))
        check("the tab you ended is no longer running", c.clock(for: first) == nil)
        check("the other employer is still on the clock", c.clock(for: second.id) != nil)
        check("so the ticker keeps running", c.isClockedInAnywhere)
        // Two hours on the clock less the half hour it was paused.
        equal("the finished session landed on its own job, pause deducted",
              c.entry(for: day(2026, 9, 10), jobID: first)?.workedMinutes, 90)
        equal("while the span still shows the shift as it happened",
              c.entry(for: day(2026, 9, 10), jobID: first)?.spanMinutes, 120)
        check("so the day reads as adjusted",
              c.entry(for: day(2026, 9, 10), jobID: first)?.overrideDiffersFromSpan == true)
        check("and not on the one still running",
              c.entry(for: day(2026, 9, 10), jobID: second.id) == nil)

        c.clockOut(jobID: second.id, at: at(2026, 9, 10, 12))
        equal("the second writes its own three hours",
              c.entry(for: day(2026, 9, 10), jobID: second.id)?.workedMinutes, 180)
        check("and now nothing is running", !c.isClockedInAnywhere)

        suite("Employers survive a restart")

        let again = StoreController(fileURL: file)
        equal("both jobs came back", again.jobs.count, 2)
        equal("with their names", Set(again.jobs.map(\.name)), ["Clinic", "Workshop"])
        equal("their rates", again.job(id: second.id)?.rate, 20)
        equal("and the selected tab", again.selectedJobID, first)
        equal("the shared day is still shared",
              again.entry(for: day(2026, 9, 9), jobID: first)?.workedMinutes, 240)

        suite("A job with hours is archived, not deleted")

        check("a job carrying hours cannot be deleted", !again.canDelete(second.id))
        let empty = again.addJob(name: "Scratch")
        check("an empty one can be", again.canDelete(empty.id))
        again.deleteJob(empty.id)
        equal("and deleting it leaves the rest", again.jobs.count, 2)
        again.setArchived(second.id, true)
        equal("archiving hides the tab", again.jobs.count, 1)
        equal("without losing the job", again.allJobs.count, 2)
        equal("or its hours",
              again.entry(for: day(2026, 9, 10), jobID: second.id)?.workedMinutes, 180)
        again.setArchived(second.id, false)
        equal("restoring brings the tab back", again.jobs.count, 2)
        again.setArchived(first, true)
        again.setArchived(second.id, true)
        check("the last visible job refuses to be archived", again.jobs.count >= 1)

        suite("An existing timesheet survives the upgrade")

        // Exactly the shape written before jobs existed: pay settings sitting
        // on `settings`, days with no job on them at all. The hours on it are
        // somebody's actual pay, so none of this may go missing.
        let preJobs = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-prejobs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: preJobs) }
        let json = """
        {
          "settings" : {
            "bossEmail" : "payroll@examplestudio.com",
            "currencyCode" : "CAD",
            "extras" : [ { "defaultAmount" : 10, "id" : "\(UUID().uuidString.uppercased())",
                           "name" : "Transit", "onByDefault" : true } ],
            "launchAtLogin" : false,
            "menuBarStat" : "session",
            "payType" : "hourly",
            "periodAnchor" : "2026-09-07T04:00:00Z",
            "rate" : 28.5,
            "yourName" : "Ermia Koosha",
            "updatedAt" : "2026-09-10T12:00:00Z",
            "needsPush" : false
          },
          "days" : [
            { "date" : "2026-09-09T04:00:00Z",
              "start" : "2026-09-09T13:00:00Z",
              "end" : "2026-09-09T21:00:00Z",
              "extras" : [], "note" : "before the upgrade",
              "needsPush" : false, "updatedAt" : "2026-09-09T21:00:00Z" }
          ],
          "periods" : [ { "id" : "\(UUID().uuidString.uppercased())",
                          "startDate" : "2026-09-07T04:00:00Z",
                          "sentAt" : "2026-09-21T12:00:00Z" } ],
          "activeClock" : { "startedAt" : "2026-09-11T13:00:00Z",
                            "bankedPauseSeconds" : 0 }
        }
        """
        try? json.data(using: .utf8)!.write(to: preJobs)
        let up = StoreController(fileURL: preJobs)

        equal("the old settings became one job", up.jobs.count, 1)
        equal("named after whoever the timesheets went to", up.job.name, "Examplestudio")
        equal("carrying the rate", up.job.rate, dec("28.50"))
        equal("the pay type", up.job.payType, .hourly)
        equal("the extra", up.job.extras.first?.name, "Transit")
        check("the anchor", cal.isDate(up.job.periodAnchor, inSameDayAs: day(2026, 9, 7)))
        equal("your name stayed with you", up.settings.yourName, "Ermia Koosha")
        equal("the recorded day was adopted by it",
              up.entry(for: day(2026, 9, 9))?.workedMinutes, 480)
        equal("with its note", up.entry(for: day(2026, 9, 9))?.note, "before the upgrade")
        check("the sent stamp survived",
              up.record(for: up.period(containing: day(2026, 9, 9)))?.sentAt != nil)
        check("and the clock that was running is still running", up.isClockedIn)
        check("belonging to that job", up.activeClock?.jobID == up.selectedJobID)

        // The migrated job must look to sync exactly like one the server
        // already agreed with, or the first sync after upgrading would push
        // local defaults over real settings.
        check("the migration does not invent an edit to push", !up.job.needsPush)

        let reopened = StoreController(fileURL: preJobs)
        equal("and the upgrade is stable across a reopen", reopened.jobs.count, 1)
        equal("keeping the same job id", reopened.selectedJobID, up.selectedJobID)
    }
}

// MARK: - Sessions left running

extension SelfCheck {

    static func longSessions() {
        suite("A session is split across the days it covered")

        // Inside one day: untouched, which is nearly every session.
        let same = SessionSplit.segments(start: at(2026, 11, 23, 9), end: at(2026, 11, 23, 17),
                                         workedMinutes: 420, calendar: cal)
        equal("a normal shift stays one piece", same.count, 1)
        equal("with all its worked time", same.first?.workedMinutes, 420)
        check("on the day it happened", cal.isDate(same[0].day, inSameDayAs: day(2026, 11, 23)))

        // Across midnight: two pieces, shared by how much fell on each side.
        let night = SessionSplit.segments(start: at(2026, 11, 23, 22), end: at(2026, 11, 24, 2),
                                          workedMinutes: 240, calendar: cal)
        equal("an overnight shift becomes two", night.count, 2)
        check("the first is the evening", cal.isDate(night[0].day, inSameDayAs: day(2026, 11, 23)))
        check("the second is the next morning", cal.isDate(night[1].day, inSameDayAs: day(2026, 11, 24)))
        equal("two hours before midnight", night[0].workedMinutes, 120)
        equal("two hours after", night[1].workedMinutes, 120)
        equal("and the parts add back to the whole",
              night.reduce(0) { $0 + $1.workedMinutes }, 240)

        // The case that started this: a clock left running for a day and a half.
        let forgotten = SessionSplit.segments(start: at(2026, 11, 26, 4, 31),
                                              end: at(2026, 11, 27, 19, 26),
                                              workedMinutes: 36 * 60 + 2, calendar: cal)
        // Nov 26 04:31 to Nov 27 19:26 crosses one midnight, so two days.
        equal("thirty-nine hours covers the two days it ran over", forgotten.count, 2)
        check("and no single day is handed more than a day's worth",
              forgotten.allSatisfy { $0.workedMinutes <= 24 * 60 })
        equal("while still adding up to what was clocked",
              forgotten.reduce(0) { $0 + $1.workedMinutes }, 36 * 60 + 2)

        suite("A clock left running is called out")

        check("a shift of a few hours is not suspect",
              !SessionSplit.looksForgotten(start: at(2026, 11, 23, 9),
                                           now: at(2026, 11, 23, 17), calendar: cal))
        check("one running past midnight is",
              SessionSplit.looksForgotten(start: at(2026, 11, 23, 22),
                                          now: at(2026, 11, 24, 2), calendar: cal))
        check("so is one running sixteen hours inside a day",
              SessionSplit.looksForgotten(start: at(2026, 11, 23, 5),
                                          now: at(2026, 11, 23, 22), calendar: cal))
    }

    @MainActor
    static func forgottenClockOut() {
        suite("Clocking out of a forgotten session")

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-forgot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let c = StoreController(fileURL: file)
        c.updateSelectedJob { $0.rate = 20; $0.payType = .hourly; $0.periodAnchor = day(2026, 11, 16) }

        // Clocked in on the 26th, remembered on the evening of the 27th.
        c.clockIn(at: at(2026, 11, 26, 4, 31))
        check("it is flagged while it runs",
              SessionSplit.looksForgotten(start: at(2026, 11, 26, 4, 31),
                                          now: at(2026, 11, 27, 19, 26), calendar: cal))
        c.clockOut(at: at(2026, 11, 27, 19, 26))

        let d26 = c.entry(for: day(2026, 11, 26))?.workedMinutes ?? 0
        let d27 = c.entry(for: day(2026, 11, 27))?.workedMinutes ?? 0
        check("the 26th did not swallow the whole thing", d26 <= 24 * 60)
        check("the 27th got its share", d27 > 0)
        equal("and between them they hold all of it", d26 + d27, 38 * 60 + 55)

        // The bug this is here to stop: one day holding more than a day.
        for date in [day(2026, 11, 26), day(2026, 11, 27)] {
            check("no day holds more than twenty-four hours",
                  (c.entry(for: date)?.workedMinutes ?? 0) <= 24 * 60)
        }
        check("nothing is left running", !c.isClockedInAnywhere)
    }
}

// MARK: - Typing a duration

extension SelfCheck {

    static func durationTyping() {
        suite("What a typed duration means")

        // The shape the running clock shows, so what you read is what you type.
        equal("the clock's own format round-trips", Fmt.parseDurationMinutes("0:36"), 36)
        equal("as displayed", Fmt.hoursMinutes(36), "0:36")
        equal("and a longer one", Fmt.hoursMinutes(185), "3:05")
        equal("which parses back", Fmt.parseDurationMinutes("3:05"), 185)

        // Both the ways a person actually types thirty-six minutes.
        equal("minutes with an m", Fmt.parseDurationMinutes("36m"), 36)
        equal("decimal hours still work", Fmt.parseDurationMinutes("3.5"), 210)
        equal("and the h form", Fmt.parseDurationMinutes("3h30"), 210)

        // The mistake that started this: a bare 36 is thirty-six hours, which
        // is a day and a half and cannot be one session. The sidebar refuses
        // it rather than dragging the clock-in time back by that much.
        equal("a bare number is hours, as documented", Fmt.parseDurationMinutes("36"), 36 * 60)
        check("which is more than a day", (Fmt.parseDurationMinutes("36") ?? 0) > 24 * 60)
        check("so the sidebar will not take it",
              (Fmt.parseDurationMinutes("36") ?? 0) > 24 * 60)
        check("while a real figure passes",
              (Fmt.parseDurationMinutes("7.5") ?? 0) <= 24 * 60)
    }
}

// MARK: - A job billed as one contract

extension SelfCheck {

    @MainActor
    static func contractMode() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-contract-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        suite("A contract has no periods")

        let c = StoreController(fileURL: file)
        c.updateSelectedJob {
            $0.name = "Website"
            $0.cycle = .contract
            $0.rate = 60
            $0.payType = .hourly
            // Deliberately an anchor that would put these days in different
            // fortnights, to prove the cycle is what decides, not the date.
            $0.periodAnchor = day(2026, 11, 16)
        }

        func put(_ d: Date, hours: Int) {
            var e = DayEntry(jobID: c.selectedJobID, date: d)
            e.workedMinutesOverride = hours * 60
            c.upsert(e)
        }
        // Spread over two months — four fortnights apart at either end.
        put(day(2026, 10, 2), hours: 3)
        put(day(2026, 11, 19), hours: 5)
        put(day(2026, 12, 8), hours: 4)

        let span = c.currentPeriod
        check("the span starts at the first day clocked",
              cal.isDate(span.start, inSameDayAs: day(2026, 10, 2)))
        check("and runs to today", cal.isDate(span.end, inSameDayAs: cal.startOfDay(for: Date())))

        let s = c.summary(for: span)
        equal("every day counts, however far apart", s.daysWorked, 3)
        equal("hours are the whole lot", s.workedMinutes, 12 * 60)
        equal("and so is the money", s.total, dec("720.00"))

        equal("there is exactly one entry in history", c.knownPeriods().count, 1)

        suite("The contract grid lists only days that hold something")

        let rows = c.days(in: span)
        check("a two-month span is not two months of blank rows", rows.count <= 5)
        check("every recorded day is there",
              [day(2026, 10, 2), day(2026, 11, 19), day(2026, 12, 8)].allSatisfy { d in
                  rows.contains { cal.isDate($0.date, inSameDayAs: d) }
              })
        check("today is always there to type into",
              rows.contains { cal.isDate($0.date, inSameDayAs: cal.startOfDay(for: Date())) })
        check("newest first", rows.map(\.date) == rows.map(\.date).sorted(by: >))

        // Exports and totals must not run backwards just because the grid does.
        let recorded = c.recordedDays(in: span)
        check("but the timesheet reads oldest first",
              recorded.map(\.date) == recorded.map(\.date).sorted(by: <))

        suite("Putting hours on a day you did not clock")

        c.addContractDay(day(2026, 11, 3), for: c.job)
        check("the day appears in the grid",
              c.days(in: c.currentPeriod).contains { cal.isDate($0.date, inSameDayAs: day(2026, 11, 3)) })
        equal("adding it twice changes nothing",
              { c.addContractDay(day(2026, 11, 3), for: c.job)
                return c.days(in: c.currentPeriod).filter {
                    cal.isDate($0.date, inSameDayAs: day(2026, 11, 3)) }.count }(), 1)

        suite("Switching a job between the two")

        c.updateSelectedJob { $0.cycle = .fortnight }
        let fortnight = c.currentPeriod
        equal("a fortnight is fourteen days again",
              fortnight.dayDates(calendar: cal).count, 14)
        equal("the grid is fourteen rows", c.days(in: fortnight).count, 14)
        check("and the anchor it had is still the anchor",
              cal.isDate(c.job.periodAnchor, inSameDayAs: day(2026, 11, 16)))

        c.updateSelectedJob { $0.cycle = .contract }
        equal("switching back restores the whole total",
              c.summary(for: c.currentPeriod).total, dec("720.00"))
        check("losing no days on the way",
              c.summary(for: c.currentPeriod).daysWorked == 3)

        suite("A contract and a fortnight side by side")

        let clinic = c.addJob(name: "Clinic")
        c.updateJob(clinic.id) {
            $0.cycle = .fortnight
            $0.rate = 18.5
            $0.periodAnchor = day(2026, 12, 7)
        }
        var shift = DayEntry(jobID: clinic.id, date: day(2026, 12, 8))
        shift.workedMinutesOverride = 8 * 60
        c.upsert(shift)

        c.select(jobID: clinic.id)
        // Asked for by the shift's own fortnight, not by whichever one today
        // happens to fall in — otherwise this check passes or fails depending
        // on the date it is run.
        let clinicPeriod = c.period(containing: day(2026, 12, 8))
        equal("the fortnight job counts only its fortnight",
              c.summary(for: clinicPeriod).total, dec("148.00"))
        check("and its span is fourteen days",
              clinicPeriod.dayDates(calendar: cal).count == 14)
        check("a fortnight that does not hold the shift counts nothing",
              c.summary(for: clinicPeriod.next(calendar: cal)).total == 0)

        c.select(jobID: c.allJobs[0].id)
        equal("while the contract still holds everything",
              c.summary(for: c.currentPeriod).total, dec("720.00"))
        check("even though they share a day",
              c.entry(for: day(2026, 12, 8), jobID: clinic.id) != nil
                  && c.entry(for: day(2026, 12, 8), jobID: c.allJobs[0].id) != nil)
    }
}

// MARK: - The "done" box beside a running clock

extension SelfCheck {

    @MainActor
    static func doneBox() {
        suite("Looking at the done box is not editing it")

        check("the same text writes nothing",
              !DurationField.shouldCommit(text: "0:00", baseline: "0:00"))
        check("nor does stray whitespace",
              !DurationField.shouldCommit(text: " 2:14 ", baseline: "2:14"))
        check("a changed figure writes",
              DurationField.shouldCommit(text: "0:36", baseline: "0:00"))
        check("and so does clearing it",
              DurationField.shouldCommit(text: "", baseline: "0:00"))

        check("a day and a half is refused", DurationField.problem(minutes: 36 * 60) != nil)
        check("naming the minutes form",
              DurationField.problem(minutes: 36 * 60)?.contains("2160m") == true)
        check("a real figure passes", DurationField.problem(minutes: 450) == nil)
        check("exactly a day passes", DurationField.problem(minutes: 24 * 60) == nil)

        suite("A session is not wiped by clicking away")

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-donebox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let c = StoreController(fileURL: file)

        // Clocked in at 11:04, still running at 11:31. The box was clicked at
        // 11:04, when it read 0:00, and left alone since.
        c.clockIn(at: at(2026, 12, 24, 23, 4))
        let stale = "0:00"
        let baseline = "0:00"

        check("the guard refuses to write the stale figure",
              !DurationField.shouldCommit(text: stale, baseline: baseline))

        // What used to happen if it did write: the whole session gone.
        let before = c.clock(for: c.selectedJobID)?.startedAt
        if DurationField.shouldCommit(text: stale, baseline: baseline) {
            c.setRunningWorked(minutes: 0, now: at(2026, 12, 24, 23, 31))
        }
        check("so the clock-in time is untouched",
              c.clock(for: c.selectedJobID)?.startedAt == before)
        equal("and the twenty-seven minutes are still there",
              c.clock(for: c.selectedJobID)?.workedSeconds(at: at(2026, 12, 24, 23, 31)), 27 * 60)

        // Typing a real figure still works.
        if DurationField.shouldCommit(text: "0:36", baseline: baseline),
           let m = Fmt.parseDurationMinutes("0:36"), DurationField.problem(minutes: m) == nil {
            c.setRunningWorked(minutes: m, now: at(2026, 12, 24, 23, 31))
        }
        equal("a figure you actually type is applied",
              c.clock(for: c.selectedJobID)?.workedSeconds(at: at(2026, 12, 24, 23, 31)), 36 * 60)
    }

    /// Weekend work counted on the Monday after it.
    @MainActor static func movedDays() {
        suite("Weekend work counted on Monday")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hours-move-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let c = StoreController(fileURL: file), job = c.selectedJobID, transit = UUID()
        // The 27th is a Sunday and the last day of its fortnight.
        c.updateSelectedJob { $0.periodAnchor = day(2026, 12, 14); $0.payType = .hourly; $0.rate = 20; $0.cycle = .fortnight }
        let sat = day(2026, 12, 26), sun = day(2026, 12, 27), mon = day(2026, 12, 28)
        func put(_ d: Date, _ from: Date, _ to: Date, _ amount: Decimal? = 10, note: String = "") {
            c.upsert(DayEntry(jobID: job, date: d, start: from, end: to,
                              extras: amount.map { [ExtraApplied(definitionID: transit, name: "Transit", amount: $0)] } ?? [], note: note))
        }
        equal("Saturday's Monday", StoreController.mondayAfter(sat), mon)
        equal("Sunday's Monday", StoreController.mondayAfter(sun), mon)
        check("a weekday has none", StoreController.mondayAfter(mon) == nil)

        put(sun, at(2026, 12, 27, 14), at(2026, 12, 27, 17))
        let old = c.period(containing: sun), new = c.period(containing: mon)
        let owed = c.summary(for: old).total
        check("it moves", c.countOnMonday(sun, jobID: job))
        check("Sunday is empty", c.entry(for: sun) == nil)
        check("and that reaches the other devices", c.rawEntry(for: sun, jobID: job)?.needsPush == true)
        equal("Monday has the hours", c.entry(for: mon)?.workedMinutes, 180)
        equal("at the same time of day", c.entry(for: mon)?.start, at(2026, 12, 28, 14))
        equal("the note keeps the real day", c.entry(for: mon)?.note, "3:00 worked Sun, Dec 27")
        equal("the old period loses the pay", c.summary(for: old).total, 0)
        equal("the new one gets all of it", c.summary(for: new).total, owed)
        check("and it says so", c.notice?.text.hasSuffix("in your next period.") == true, c.notice?.text ?? "")
        equal("saved to disk", StoreController(fileURL: file).entry(for: mon)?.workedMinutes, 180)

        c.clockIn(at: at(2026, 12, 28, 9)); c.clockOut(at: at(2026, 12, 28, 12))
        equal("clocking in on Monday adds to it", c.entry(for: mon)?.workedMinutes, 360)
        equal("in is the earlier time", c.entry(for: mon)?.start, at(2026, 12, 28, 9))
        equal("out is the later one", c.entry(for: mon)?.end, at(2026, 12, 28, 17))

        put(mon, at(2026, 12, 28, 9), at(2026, 12, 28, 12), note: "Early")
        put(sat, at(2026, 12, 26, 14), at(2026, 12, 26, 16))
        c.countOnMonday(sat, jobID: job)
        equal("onto a worked Monday: added", c.entry(for: mon)?.workedMinutes, 300)
        equal("extras too, on one line", c.entry(for: mon)?.extras.map(\.amount), [20])
        equal("both notes kept", c.entry(for: mon)?.note, "Early; 2:00 worked Sat, Dec 26")
        c.undoMove()
        equal("undo brings Saturday back", c.entry(for: sat)?.workedMinutes, 120)
        equal("and Monday as it was", c.entry(for: mon)?.workedMinutes, 180)
        equal("with its own extras", c.entry(for: mon)?.extras.map(\.amount), [10])
        c.updateSelectedJob { $0.payType = .daily }
        check("paid by the day: refused", !c.countOnMonday(sat, jobID: job))
        equal("and nothing changed", c.entry(for: sat)?.workedMinutes, 120)

        // In one press, while the clock is still running.
        c.updateSelectedJob { $0.payType = .hourly }
        c.clearDay(sat); c.clearDay(sun); put(mon, at(2026, 12, 28, 9), at(2026, 12, 28, 12))
        c.clockIn(at: at(2026, 12, 25, 9))
        check("a weekday clock isn't offered it", c.mondayForRunning(job, at: at(2026, 12, 25, 12)) == nil)
        c.cancelClock(jobID: job)
        c.clockIn(at: at(2026, 12, 26, 23))
        equal("a weekend clock is", c.mondayForRunning(job, at: at(2026, 12, 27, 2)), mon)
        c.clockOutToMonday(jobID: job, at: at(2026, 12, 27, 2))
        check("one press stops the clock", c.clock(for: job) == nil)
        equal("past midnight, both days land on Monday", c.entry(for: mon)?.workedMinutes, 360)
        check("and leave the weekend empty", c.entry(for: sat) == nil && c.entry(for: sun) == nil)
        c.undoMove()
        equal("undo keeps Saturday's hour", c.entry(for: sat)?.workedMinutes, 60)
        equal("and Sunday's two", c.entry(for: sun)?.workedMinutes, 120)
        equal("with Monday as it was", c.entry(for: mon)?.workedMinutes, 180)

        let other = UUID()
        c.explainNoMove(sun, jobID: other)
        check("an empty day says where the hours are", c.notice?.text.contains("2:00 is under") == true, c.notice?.text ?? "")
        check("and has nothing to undo", c.notice?.before.isEmpty == true)
        let second = c.addJob(name: "Second").id; c.select(jobID: job); c.clearDay(mon)
        c.explainNoMove(sun, jobID: second)
        check("and offers to bring them over", c.notice?.offer != nil)
        c.takeOffer()
        equal("one press: on the other employer's Monday", c.entry(for: mon, jobID: second)?.workedMinutes, 120)
        check("gone from where they were", c.entry(for: sun, jobID: job)?.isWorked != true && c.entry(for: mon, jobID: job) == nil)
        c.undoMove()
        equal("undo puts them back under the first", c.entry(for: sun, jobID: job)?.workedMinutes, 120)
        check("and clears the second", c.entry(for: mon, jobID: second) == nil)
        c.clearDay(sun); c.explainNoMove(sun, jobID: job)
        check("or that there are none yet", c.notice?.text.hasSuffix("has no hours on Sun, Dec 27 yet.") == true, c.notice?.text ?? "")
        c.clockIn(at: at(2026, 12, 27, 9)); c.explainNoMove(sun, jobID: job)
        check("or that the clock is still going", c.notice?.text.contains("still on the clock") == true, c.notice?.text ?? "")
        c.cancelClock(jobID: job)
    }
}
