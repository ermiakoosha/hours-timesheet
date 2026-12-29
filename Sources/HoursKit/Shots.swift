import Foundation
import SwiftUI
import AppKit

/// Renders the panel and a sample timesheet to PNGs against a throwaway store,
/// so the layout can be inspected without clicking through the menu bar. Never
/// touches the real data file.
@MainActor
public enum Shots {

    public static func render(to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let storeURL = directory.appendingPathComponent("sample-store.json")
        try? FileManager.default.removeItem(at: storeURL)
        let controller = StoreController(fileURL: storeURL)
        seed(controller)

        var written: [URL] = []

        // A full timesheet export, using the same code path the button uses.
        let period = controller.knownPeriods().first { !controller.recordedDays(in: $0).isEmpty } ?? controller.currentPeriod
        let result = try Exporter.export(
            period: period,
            days: controller.recordedDays(in: period),
            settings: controller.settings,
            job: controller.job,
            summary: controller.summary(for: period),
            into: directory
        )
        written.append(result.pngURL)
        written.append(result.xlsxURL)

        // Every page, as the window shows it, at two times of day and at the
        // smallest size the window goes to.
        recent(controller)
        controller.clockIn(jobID: controller.allJobs[0].id, at: Date().addingTimeInterval(-2 * 3600 - 14 * 60))
        let big = NSSize(width: 1180, height: 740), least = NSSize(width: 940, height: 600)
        for (name, pane, hour, size) in [("clock-night", Pane.clock, 20.4, big), ("clock-day", .clock, 13.2, big), ("clock-dusk-small", .clock, 18.6, least),
                                         ("timesheet", .period, 20.4, big), ("timesheet-small", .period, 13.2, least),
                                         ("history", .history, 20.4, big), ("settings", .settings, 13.2, big)] {
            let page = MainWindowView(pane: pane, fixedHour: hour)
                .environmentObject(controller)
                .environmentObject(CloudAccount(namespace: "shots", persists: false))
            written.append(try hosted(page, size: size, to: directory.appendingPathComponent("window-\(name).png")))
        }
        controller.clockIn(jobID: secondJobID!, at: Date().addingTimeInterval(-41 * 60))
        controller.pauseClock(jobID: controller.allJobs[0].id)
        written.append(try hosted(MainWindowView(fixedHour: 9.5).environmentObject(controller)
            .environmentObject(CloudAccount(namespace: "shots", persists: false)), size: big, to: directory.appendingPathComponent("window-clock-two.png")))

        // The timesheet with two clocks going, and a contract at the smallest size, where the header is fullest.
        for (name, pick, size, contract) in [("timesheet-two", 1, big, false), ("timesheet-contract-small", 1, least, true), ("timesheet-off", 0, least, false)] {
            if pick == 0 { controller.clockOut(jobID: controller.allJobs[0].id) }
            controller.select(jobID: controller.allJobs[pick].id)
            controller.updateSelectedJob { $0.cycle = contract ? .contract : .fortnight }
            written.append(try hosted(MainWindowView(pane: .period, fixedHour: 9.5).environmentObject(controller)
                .environmentObject(CloudAccount(namespace: "shots", persists: false)), size: size, to: directory.appendingPathComponent("window-\(name).png")))
        }

        // A weekend day with work, then counted on its Monday.
        var weekend = Calendar.current.startOfDay(for: Date())
        while StoreController.mondayAfter(weekend) == nil { weekend = Calendar.current.date(byAdding: .day, value: -1, to: weekend)! }
        controller.clearDay(weekend); controller.clearDay(StoreController.mondayAfter(weekend)!)
        controller.upsert(DayEntry(jobID: controller.selectedJobID, date: weekend, start: weekend.addingTimeInterval(14 * 3600), end: weekend.addingTimeInterval(17 * 3600)))
        controller.focusPeriodStart = controller.period(containing: weekend).start
        for (name, pane, size) in [("weekend-before", Pane.period, big), ("weekend-small", .period, least), ("weekend-clock", .clock, least), ("weekend-after", .period, big), ("weekend-clock-after", .clock, least), ("weekend-running", .clock, least), ("weekend-running-big", .clock, big)] {
            if name == "weekend-running" { controller.clockIn(at: Date().addingTimeInterval(-3000)) }
            if name == "weekend-after" { controller.countOnMonday(weekend, jobID: controller.selectedJobID) }
            controller.focusPeriodStart = controller.period(containing: weekend).start
            written.append(try hosted(MainWindowView(pane: pane, fixedHour: 9.5).environmentObject(controller)
                .environmentObject(CloudAccount(namespace: "shots", persists: false)), size: size, to: directory.appendingPathComponent("window-\(name).png")))
        }

        for door in [CloudAccount.Door.signIn, .create] {
            let sheet = AccountSheet(door: door).environmentObject(CloudAccount(namespace: "shots", persists: false))
            written.append(try hosted(sheet, to: directory.appendingPathComponent("account-\(door.rawValue).png")))
        }
        return written
    }

    /// Drawn in a real window that is never shown: fields, digits and all.
    private static func hosted<V: View>(_ view: V, size: NSSize? = nil, to url: URL) throws -> URL {
        SceneRenderer.still = true
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Long enough for anything that settles after the first layout.
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw ExportError.renderFailed }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw ExportError.renderFailed }
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Made-up weeks leading up to today, so the coil has a past.
    private static func recent(_ c: StoreController) {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        for back in 1..<45 {
            let day = cal.date(byAdding: .day, value: -back, to: today)!
            func at(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: day)! }
            if !cal.isDateInWeekend(day) {
                c.upsert(DayEntry(jobID: c.allJobs[0].id, date: day, start: at(9 + back % 3, 15 * (back % 4)), end: at(16 + back % 3, 30),
                                  workedMinutesOverride: back % 7 == 2 ? 300 : nil))
            }
            if back % 3 == 0 {
                c.upsert(DayEntry(jobID: secondJobID!, date: day, start: at(19, 0), end: at(21 + back % 2, 40)))
            }
        }
    }

    /// Set by `seed` so the shots can switch to the second employer.
    private static var secondJobID: UUID?

    /// A realistic fortnight: a normal day, a short day, the long-break day,
    /// a day off, and transit on three of them — plus a second employer, with
    /// one day the two of them share.
    private static func seed(_ c: StoreController) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current

        let anchor = cal.date(from: DateComponents(year: 2026, month: 8, day: 11))!
        let transit = ExtraDefinition(name: "Transit", defaultAmount: 10)
        let parking = ExtraDefinition(name: "Parking", defaultAmount: Decimal(string: "4.50")!)

        c.updateSettings { $0.yourName = "Ermia Koosha" }
        c.updateSelectedJob {
            $0.name = "Example Studio"
            $0.rate = Decimal(string: "28.50")!
            $0.payType = .hourly
            $0.currencyCode = "CAD"
            $0.periodAnchor = anchor
            $0.bossEmail = "boss@example.com"
            $0.extras = [transit, parking]
        }

        func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 8, day: d, hour: h, minute: m))!
        }
        func startOfDay(_ d: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 8, day: d))!
        }

        func put(_ d: Int, from: (Int, Int)?, to: (Int, Int)?, override: Int? = nil,
                 extras: [ExtraDefinition] = [], note: String = "") {
            var entry = DayEntry(date: startOfDay(d))
            if let from { entry.start = date(d, from.0, from.1) }
            if let to { entry.end = date(d, to.0, to.1) }
            entry.workedMinutesOverride = override
            entry.extras = extras.map {
                ExtraApplied(definitionID: $0.id, name: $0.name, amount: $0.defaultAmount)
            }
            entry.note = note
            c.upsert(entry)
        }

        put(11, from: (9, 0),  to: (17, 0),  extras: [transit])
        put(12, from: (9, 0),  to: (14, 30))
        put(13, from: (16, 0), to: (21, 0), override: 180, extras: [transit],
            note: "Two hours off mid-shift")
        put(15, from: (8, 30), to: (16, 0), extras: [transit, parking])
        put(17, from: (9, 0),  to: (13, 0))
        put(18, from: nil, to: nil, override: 90, note: "Called in from home")

        // The second employer: a different rate, a different cycle, and a
        // Saturday the two of them share — morning at one, afternoon at the
        // other. That shared day is the whole reason days are keyed by job.
        let second = c.addJob(name: "Sample Clinic")
        secondJobID = second.id
        c.updateJob(second.id) {
            $0.rate = Decimal(string: "35.00")!
            $0.payType = .hourly
            $0.currencyCode = "CAD"
            $0.periodAnchor = anchor
            $0.bossEmail = "clinic@example.com"
            $0.colorIndex = 1
        }

        func putSecond(_ d: Int, from: (Int, Int), to: (Int, Int), note: String = "") {
            var entry = DayEntry(jobID: second.id, date: startOfDay(d))
            entry.start = date(d, from.0, from.1)
            entry.end = date(d, to.0, to.1)
            entry.note = note
            c.upsert(entry)
        }

        putSecond(15, from: (17, 30), to: (20, 30), note: "Evening, after the clinic")
        putSecond(19, from: (10, 0), to: (15, 0))
        putSecond(20, from: (10, 0), to: (16, 0))

        c.select(jobID: c.allJobs[0].id)
    }
}
