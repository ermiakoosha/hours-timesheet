import SwiftUI
import AppKit

/// The front page: today on the coil, what the clock says, and a button per
/// employer. Turn the coil to look back through the days.
struct ClockPane: View {
    @EnvironmentObject var c: StoreController
    @EnvironmentObject var account: CloudAccount
    @Environment(\.accessibilityReduceMotion) private var calm
    var openTimesheet: () -> Void = {}
    var fixedHour: Double?

    /// The day in front. 0 is today, -1 yesterday.
    @State private var focus: Double = 0
    @State private var target: Double = 0
    @State private var hover: (id: String, at: CGPoint)?
    @State private var wave = 9.0
    @State private var splashed: UUID?
    /// Goes up each time the big figure is clicked.
    @State private var editTime = 0
    @State private var rippleColor = Color.white
    @State private var memo = Memo()
    private final class Memo { var key: [Int] = [], marks: [CoilMark] = [] }
    private static var arrived = false
    private static let reach = 60
    /// The day last moved to, for BoxTest.
    static var inFront = 0

    var body: some View {
        GeometryReader { geo in
            let r = min(geo.size.height * 0.335, geo.size.width * 0.245)
            let center = CGPoint(x: max(r * 1.28, geo.size.width * 0.31), y: geo.size.height * 0.475)
            let marks = self.marks
            ZStack(alignment: .topLeading) {
                TimelineView(.everyMinute) { tick in
                    Coil(center: center, radius: r, focus: focus, wave: wave, marks: marks,
                         hour: fixedHour ?? SkyTone.hour(tick.date), hover: hover?.id,
                         burst: marks.last { $0.day == 0 && $0.jobID == splashed }?.id, waveColor: rippleColor)
                }

                CoilPointer(onTravel: { travel($0) }, onSettle: { settle() }, onNotch: { hover = nil; go(Int(target.rounded()) + $0) },
                            onPoint: { p in point(p, marks, center, r) },
                            onClick: { p in click(p, marks, center, r) })

                if day == 0 { beats(marks, center, r) }
                Steady(key: [center.x, center.y, r]) { ZStack { hours(center, r) } }.equatable()
                Face(day: day, r: r, editTime: editTime, go: { go($0) }, changeTime: { editTime += 1 }, openTimesheet: openTimesheet)
                    .equatable()
                    .frame(width: r * 1.62).position(center)
                tip(marks, geo.size)

                VStack(alignment: .trailing, spacing: 14) {
                    ForgottenNotes(compact: true).frame(width: 300)
                    Spacer(minLength: 0)
                    // Neither has anything to do with which day is in front, so
                    // turning the coil must not work out the pay again.
                    Steady { Tally(open: openTimesheet) }.equatable()
                    Steady { Dock(onChange: { job in splash(job) }) }.equatable()
                }
                .padding(.horizontal, 24)
                .padding(.top, 70)
                .padding(.bottom, 20)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomTrailing)
            }
        }
        .clipped()
        .onAppear {
            guard !Self.arrived, !calm, fixedHour == nil else { return }
            Self.arrived = true
            focus = -7
            withAnimation(.timingCurve(0.16, 0.9, 0.25, 1, duration: 1.5)) { focus = 0 }
        }
    }

    // MARK: What is on the coil

    private var day: Int { Int(target.rounded()) }
    private var today: Date { Days.today }
    private func date(_ n: Int) -> Date { Days.date(n) }

    /// The same list until the hours change or the minute does.
    private var marks: [CoilMark] {
        let key = [c.revision, Int(Date().timeIntervalSinceReferenceDate / 60)]
        if memo.key != key { memo.marks = c.coilMarks(back: Self.reach); memo.key = key }
        return memo.marks
    }

    // MARK: Moving through the days

    private func travel(_ d: Double) {
        hover = nil
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            focus = min(0.25, max(-Double(Self.reach), focus + d))
            target = focus
        }
    }
    private func settle() { go(Int(focus.rounded())) }
    private func go(_ n: Int) {
        target = Double(min(0, max(-Self.reach, n)))
        Self.inFront = Int(target)
        withAnimation(calm ? nil : .spring(duration: 0.55, bounce: 0.12)) { focus = target }
    }

    private func nearest(_ p: CGPoint, _ marks: [CoilMark], _ center: CGPoint, _ r: CGFloat) -> CoilMark? {
        // The words sit inside the ring; pointing at them is not pointing at a day.
        guard hypot(p.x - center.x, p.y - center.y) > r * 0.84 else { return nil }
        let cam = CoilCamera(center: center, radius: r, focus: focus)
        var best: (CoilMark, CGFloat)?
        for m in marks where focus - Double(m.day) < 24 {
            for i in 0...10 {
                guard let s = cam.spot(Double(m.day), m.from + (m.to - m.from) * Double(i) / 10, lane: m.lane), s.ago > -0.6 else { continue }
                let d = hypot(s.point.x - p.x, s.point.y - p.y)
                if d < 16, d < (best?.1 ?? .infinity) { best = (m, d) }
            }
        }
        return best?.0
    }
    private func point(_ p: CGPoint?, _ marks: [CoilMark], _ center: CGPoint, _ r: CGFloat) {
        let found = p.flatMap { nearest($0, marks, center, r) }
        if found?.id != hover?.id { hover = found.map { ($0.id, p!) } }
    }
    private func click(_ p: CGPoint, _ marks: [CoilMark], _ center: CGPoint, _ r: CGFloat) {
        guard let m = nearest(p, marks, center, r) else { return }
        hover = nil
        c.select(jobID: m.jobID)
        go(m.day)
    }

    @ViewBuilder
    private func tip(_ marks: [CoilMark], _ size: CGSize) -> some View {
        if let hover, let m = marks.first(where: { $0.id == hover.id }), let job = c.job(id: m.jobID) {
            let entry = c.entry(for: date(m.day), jobID: m.jobID) ?? DayEntry(jobID: m.jobID, date: date(m.day))
            Text("\(job.name), \(Days.name(m.day)): \(Fmt.hoursMinutes(c.liveWorkedMinutes(for: entry))), \(Fmt.money(c.liveDayTotal(for: entry), code: job.currencyCode))")
                .num(13, .semibold)
                .foregroundStyle(Ink.navy)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .fixedSize()
                .position(x: min(max(hover.at.x, 170), size.width - 170), y: max(80, hover.at.y - 34))
                .allowsHitTesting(false)
        }
    }

    // MARK: Around the ring

    private func hours(_ center: CGPoint, _ r: CGFloat) -> some View {
        ForEach([("noon", 0.0, -0.80), ("6 pm", 0.79, 0.0), ("midnight", 0.0, 0.80), ("6 am", -0.79, 0.0)], id: \.0) { h in
            Text(h.0).type(12, .semibold).foregroundStyle(.white.opacity(0.85)).shadow(color: Ink.navy, radius: 3).fixedSize()
                .position(x: center.x + r * h.1, y: center.y + r * h.2)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func beats(_ marks: [CoilMark], _ center: CGPoint, _ r: CGFloat) -> some View {
        let cam = CoilCamera(center: center, radius: r, focus: 0)
        ForEach(marks.filter { $0.live && $0.day == 0 && c.clock(for: $0.jobID)?.isPaused == false }) { m in
            if let s = cam.spot(0, m.to, lane: m.lane) {
                Sparks(color: NSColor(m.color)).frame(width: r, height: r).position(s.point)
                    .opacity(abs(focus) < 0.4 ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
    }

    private func splash(_ job: Job) {
        rippleColor = JobPalette.color(job.colorIndex)
        go(0)
        guard !calm else { return }
        splashed = job.id
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { wave = 0 }
        DispatchQueue.main.async { withAnimation(.linear(duration: 2.4)) { wave = 2.4 } }
    }
}

/// Days counted from today: 0 is today, -1 yesterday.
private enum Days {
    static var today: Date { Calendar.current.startOfDay(for: Date()) }
    static func date(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: today) ?? today }
    static func name(_ n: Int) -> String {
        n == 0 ? "today" : n == -1 ? "yesterday" : "\(Fmt.weekday.string(from: date(n))), \(Fmt.monthDay.string(from: date(n)))"
    }
}

extension StoreController {
    /// The last so many days as marks around the ring, running clocks included.
    func coilMarks(back: Int) -> [CoilMark] {
        let c = self, cal = Calendar.current, today = Days.today
        var out: [CoilMark] = []
        func hour(_ d: Date, _ of: Date) -> Double { d.timeIntervalSince(of) / 3600 }
        func index(_ d: Date) -> Int { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: d)).day ?? 0 }
        for job in c.jobs {
            for d in c.recordedDays(from: Days.date(-back), through: today, jobID: job.id) where d.isWorked {
                let worked = Double(d.workedMinutes) / 60
                let from = d.start.map { hour($0, cal.startOfDay(for: d.date)) } ?? 9
                let to = from + (d.spanMinutes.map { Double($0) / 60 } ?? worked)
                out.append(CoilMark(jobID: job.id, day: index(d.date), from: from, to: max(to, from + 0.1),
                                    worked: worked, color: JobPalette.color(job.colorIndex)))
            }
            if let clock = c.clock(for: job.id) {
                // To the minute: finer than that can't be seen, and would mean
                // a new picture every time anything asked.
                let now = Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
                for piece in SessionSplit.segments(start: clock.startedAt, end: max(now, clock.startedAt), workedMinutes: 0) {
                    let from = hour(piece.start, piece.day)
                    out.append(CoilMark(jobID: job.id, day: index(piece.day), from: from,
                                        to: max(hour(piece.end, piece.day), from + 0.12), worked: 24,
                                        color: JobPalette.color(job.colorIndex), live: true))
                }
            }
        }
        // Two employers at the same hour of the same day ride side by side.
        for i in out.indices {
            let clash = out[..<i].filter { $0.day == out[i].day && $0.from < out[i].to && out[i].from < $0.to && $0.jobID != out[i].jobID }
            out[i].lane = clash.isEmpty ? 0 : (clash.map(\.lane).max() ?? 0) + 1
        }
        return out
    }
}

// MARK: - The face

/// The words inside the ring. They change with the day in front and with the
/// hours, not with every step of the coil turning.
private struct Face: View, Equatable {
    @EnvironmentObject var c: StoreController
    let day: Int
    let r: CGFloat
    let editTime: Int
    let go: (Int) -> Void
    let changeTime: () -> Void
    let openTimesheet: () -> Void
    static func == (a: Self, b: Self) -> Bool { a.day == b.day && a.r == b.r && a.editTime == b.editTime }

    /// For a past day: the chosen employer, or whoever that day was worked for.
    private var shownJob: Job {
        guard day != 0, c.entry(for: Days.date(day)) == nil else { return c.job }
        return c.otherJobsWorking(on: Days.date(day), excluding: c.selectedJobID).first ?? c.job
    }

    var body: some View {
        let job = shownJob, running = day == 0 && c.isClockedIn
        let entry = c.entry(for: Days.date(day), jobID: job.id) ?? DayEntry(jobID: job.id, date: Days.date(day))
        return VStack(spacing: r * 0.045) {
            HStack(spacing: 8) {
                Button { go(day - 1) } label: { Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(PillButton(kind: .ghost, height: 26))
                    .accessibilityLabel("Day before")
                Circle().fill(JobPalette.color(job.colorIndex)).frame(width: 10, height: 10)
                    .overlay(Circle().stroke(.white.opacity(0.55), lineWidth: 1.5))
                Text("\(job.name), \(Days.name(day))").type(min(18, r * 0.075), .semibold).lineLimit(1)
                Button { go(day + 1) } label: { Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(PillButton(kind: .ghost, height: 26))
                    .disabled(day == 0)
                    .accessibilityLabel("Day after")
            }

            if running {
                Live(ticker: c.ticker) {
                    VStack(spacing: r * 0.045) {
                        Button { changeTime() } label: {
                            Digits(text: Fmt.stopwatch(c.runningSeconds), small: 2, dimmed: c.isPaused)
                                .frame(maxWidth: r * 1.24).frame(height: r * 0.36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Click to change the time")
                        .accessibilityLabel("\(Fmt.hoursMinutes(c.runningSeconds / 60)) worked. Change the time")
                        Text(runningPay(job)).num(min(26, r * 0.1), .semibold)
                    }
                }
                RunningEditor(focus: editTime)
            } else {
                Digits(text: Fmt.hoursMinutes(entry.workedMinutes))
                    .frame(maxWidth: r * 1.14).frame(height: r * 0.38)
                    .accessibilityElement().accessibilityLabel("\(Fmt.hoursMinutes(entry.workedMinutes)) worked")
                Text(entry.hasAnyData ? Fmt.money(PayMath.dayTotal(for: entry, job: job), code: job.currencyCode)
                     : day == 0 ? "Nothing yet today" : "No hours")
                    .num(min(26, r * 0.1), .semibold)
                HStack(spacing: 2) {
                    if let s = entry.start, let e = entry.end {
                        Text("\(Fmt.time(s)) to \(Fmt.time(e))").num(13).foregroundStyle(Ink.soft)
                    }
                    Button(entry.hasAnyData ? "Edit" : "Add hours") { edit(job) }.buttonStyle(.ghost)
                    if entry.isWorked, let monday = StoreController.mondayAfter(entry.date) {
                        Button("Count on Monday") { c.countOnMonday(entry.date, jobID: job.id) }.buttonStyle(.ghost)
                            .help("Bill this work on \(StoreController.dayName(monday)) instead")
                    }
                    if day != 0 { Button("Today") { go(0) }.buttonStyle(.ghost) }
                }
                .frame(height: 34)
            }
        }
        .foregroundStyle(.white)
    }

    private func runningPay(_ job: Job) -> String {
        if c.isPaused { return "Paused" }
        guard job.payType == .hourly else { return "\(Fmt.money(job.rate, code: job.currencyCode)) \(job.payType.ratePerLabel)" }
        return Fmt.money(PayMath.round(job.rate * Decimal(c.runningMinutes) / 60, places: 2), code: job.currencyCode)
    }

    private func edit(_ job: Job) {
        c.select(jobID: job.id)
        c.focusPeriodStart = c.period(containing: Days.date(day), for: job).start
        openTimesheet()
    }
}

// MARK: - The period

private struct Tally: View {
    @EnvironmentObject var c: StoreController
    let open: () -> Void
    var body: some View {
        let period = c.currentPeriod, s = c.summary(for: period), contract = c.job.cycle == .contract
        return VStack(alignment: .trailing, spacing: 6) {
            Text(contract ? "Contract to date" : "This period so far").type(14, .semibold)
            Text(Fmt.money(c.liveTotal(for: period), code: c.job.currencyCode))
                .num(44, .semibold).tracking(-1).lineLimit(1).minimumScaleFactor(0.6)
            Text("\(Fmt.hoursMinutes(c.liveWorkedMinutes(for: period))) over \(s.daysWorked) day\(s.daysWorked == 1 ? "" : "s")"
                 + (contract ? "" : ", ends \(Fmt.monthDay.string(from: period.end))"))
                .num(14).foregroundStyle(Ink.soft)
            Button("Open timesheet", action: open).buttonStyle(.line).padding(.top, 6)
        }
        .foregroundStyle(.white)
    }
}

/// Contents that depend only on the store they watch, not on whoever put them
/// here. They still update when the store does.
private struct Steady<Content: View>: View, Equatable {
    var key: [CGFloat] = []
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
}

// MARK: - Employers along the bottom

/// Every employer's timer. They run independently, so each has its own card
/// and its own button, and more than one can be going at once.
struct Dock: View {
    @EnvironmentObject var c: StoreController
    var onChange: (Job) -> Void = { _ in }

    var body: some View {
        if c.jobs.count <= 4 {
            HStack(spacing: 10) { cards }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { cards.frame(width: 280) }
            }
        }
    }
    private var cards: some View {
        ForEach(c.jobs) { DockCard(job: $0, crowded: c.jobs.count > 2, onChange: onChange) }
    }
}

private struct DockCard: View {
    @EnvironmentObject var c: StoreController
    @EnvironmentObject var account: CloudAccount
    let job: Job
    let crowded: Bool
    let onChange: (Job) -> Void

    var body: some View {
        let clock = c.clock(for: job.id), tint = JobPalette.color(job.colorIndex), selected = job.id == c.selectedJobID
        HStack(spacing: 6) {
            Button { c.select(jobID: job.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.name).type(16, .semibold).lineLimit(1)
                    if let clock {
                        Live(ticker: c.ticker) {
                            Text((clock.isPaused ? "Paused at " : "") + Fmt.stopwatch(clock.workedSeconds(at: c.now)))
                                .num(13, .semibold)
                        }
                    } else {
                        Text("\(Fmt.money(job.rate, code: job.currencyCode)) \(job.payType.ratePerLabel)")
                            .num(13).foregroundStyle(Ink.soft)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])

            if let clock {
                Button {
                    c.togglePause(jobID: job.id)
                    Task { await account.syncNow() }
                } label: {
                    if crowded { Image(systemName: clock.isPaused ? "play.fill" : "pause.fill") }
                    else { Text(clock.isPaused ? "Resume" : "Pause") }
                }
                .buttonStyle(PillButton(kind: .ghost, height: 44))
                .help(clock.isPaused ? "Resume" : "Pause")
                .accessibilityLabel(clock.isPaused ? "Resume" : "Pause")
            }
            Button(clock == nil ? "Clock in" : "Clock out") {
                c.select(jobID: job.id)
                if clock == nil { c.clockIn(jobID: job.id) } else { c.clockOut(jobID: job.id) }
                onChange(job)
                // Straight away: waiting would leave the phone and the website
                // showing a clock that is not running.
                Task { await account.syncNow() }
            }
            .buttonStyle(PillButton(kind: clock == nil ? .tinted(tint) : .solid, height: 48))
            .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 10)
        .card(16, fill: selected ? Ink.well2 : Ink.well)
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint, lineWidth: 2) }
        }
    }
}

// MARK: - The running session

/// Two ways to correct a running clock: say when you started, or just say how
/// much you have done. Setting either one moves the other.
struct RunningEditor: View {
    @EnvironmentObject var c: StoreController
    @EnvironmentObject var account: CloudAccount
    var focus = 0
    @State private var workedEdit = ""
    @State private var problem: String?
    /// What the box read when the cursor went into it. Anything else means the
    /// person typed; the same thing means they only looked.
    @State private var baseline = ""
    @State private var discarding = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Text(sinceLabel).foregroundStyle(Ink.soft)
                DateField(date: Binding(
                    get: { c.activeClock?.startedAt ?? Date() },
                    set: { c.setClockStart($0) }
                ))
                .frame(width: 70)
                .accessibilityLabel("Start time")

                Text("worked").foregroundStyle(Ink.soft)
                TextField("", text: $workedEdit)
                    .textFieldStyle(WellField())
                    .num(13)
                    .frame(width: 56)
                    .focused($editing)
                    .onSubmit { commit() }
                    .onExitCommand { follow(); editing = false }
                    .accessibilityLabel("Worked so far")
                    .help("What you have actually done: 0:36, 3:30, 45m, or 3.5 for three and a half hours")
            }
            .type(13)

            if let problem {
                Text(problem).type(12).foregroundStyle(Ink.amber)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else if c.runningPausedSeconds > 0 {
                Live(ticker: c.ticker) {
                    Text("\(Fmt.hoursMinutes(c.runningPausedSeconds / 60)) of breaks taken out").num(12).foregroundStyle(Ink.soft)
                }
            }

            HStack(spacing: 2) {
                Button("\u{2212}5 min") { nudge(-5) }
                    .disabled(c.runningSeconds < 300)
                    .help("Take five minutes off")
                    .accessibilityLabel("Five minutes less")
                Button("+5 min") { nudge(5) }
                    .help("Add five minutes")
                    .accessibilityLabel("Five minutes more")
                Button("Discard") { discarding = true }
            }
            .fixedSize()
                .buttonStyle(PillButton(kind: .ghost, height: 26))
                .confirmationDialog("Discard this session?", isPresented: $discarding) {
                    Button("Discard \(Fmt.hoursMinutes(c.runningSeconds / 60))", role: .destructive) { c.cancelClock() }
                } message: { Text("The time on this clock will not be saved to any day.") }

            if let monday = c.mondayForRunning(c.selectedJobID) {
                Button("Clock out onto Monday") {
                    editing = false
                    c.clockOutToMonday(jobID: c.selectedJobID)
                    Task { await account.syncNow() }
                }
                .buttonStyle(PillButton(kind: .line, height: 30))
                .help("Clock out now and bill this work on \(StoreController.dayName(monday))")
            }
        }
        .background {
            // The box follows the clock, except while you are typing in it.
            Live(ticker: c.ticker) {
                Color.clear.onChange(of: c.runningSeconds / 60) { if !editing { follow() } }
            }
        }
        .onAppear { follow() }
        .onChange(of: c.selectedJobID) { follow() }
        .onChange(of: c.activeClock?.startedAt) { if !editing { follow() } }
        .onChange(of: focus) { editing = true }
        .onChange(of: editing) { _, on in if on { follow() } else { commit() } }
    }

    /// Moves the start, so the seconds and any breaks stay as they were.
    private func nudge(_ minutes: Int) {
        guard let start = c.activeClock?.startedAt else { return }
        editing = false
        c.setClockStart(start.addingTimeInterval(Double(-minutes * 60)))
        follow()
        Task { await account.syncNow() }
    }

    private var sinceLabel: String {
        guard let start = c.activeClock?.startedAt, !Calendar.current.isDateInToday(start) else { return "started" }
        return "started \(Calendar.current.isDateInYesterday(start) ? "yesterday" : Fmt.monthDay.string(from: start))"
    }

    private func follow() {
        // Same shape as the big figure above it. Showing 0.60 next to 0:36 is
        // what made typing "36" read as thirty-six minutes.
        workedEdit = Fmt.hoursMinutes(c.runningSeconds / 60)
        baseline = workedEdit
        problem = nil
    }

    private func commit() {
        guard c.isClockedIn else { return }
        // Clicking in and back out without typing writes nothing. The box
        // freezes while the cursor is in it, so its text is stale the moment
        // you look away, and writing that back would lose time.
        guard DurationField.shouldCommit(text: workedEdit, baseline: baseline),
              let minutes = Fmt.parseDurationMinutes(workedEdit) else { follow(); return }
        if let wrong = DurationField.problem(minutes: minutes) {
            follow()
            problem = wrong
            return
        }
        c.setRunningWorked(minutes: minutes)
        follow()
        Task { await account.syncNow() }
    }
}

/// A clock left running overnight adds tens of hours without ever looking like
/// it did anything. Say so, and say when it started, because that is the thing
/// that needs correcting.
struct ForgottenNotes: View {
    @EnvironmentObject var c: StoreController
    var compact = false
    var body: some View {
        ForEach(c.forgottenSessions(), id: \.job.id) { stale in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Ink.amber)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(stale.job.name) has been on the clock since \(Fmt.dayAndTime(stale.clock.startedAt)).")
                        .type(13, .semibold)
                    Text("Forgot to clock out? Fix the start time or the hours \(compact ? "in the ring" : "on the Clock page"), or clock out and correct the day.")
                        .type(12).foregroundStyle(Ink.soft)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if stale.job.id != c.selectedJobID {
                    Button("Open") { c.select(jobID: stale.job.id) }.buttonStyle(PillButton(kind: .line, height: 26))
                }
            }
            .foregroundStyle(.white)
            .padding(12)
            .card(16)
        }
    }
}

// MARK: - On every other page

/// The clock for the employer you are looking at, small enough to sit in the
/// top bar, so starting and stopping is never more than one click away.
struct MiniClock: View {
    @EnvironmentObject var c: StoreController
    @EnvironmentObject var account: CloudAccount
    /// Beside the ring, which already shows the time and who else is running.
    var besideRing = false

    var body: some View {
        HStack(spacing: 8) {
            ForEach(besideRing ? [] : c.otherRunningClocks(), id: \.job.id) { other in
                Button { c.select(jobID: other.job.id) } label: {
                    Circle().fill(JobPalette.color(other.job.colorIndex)).frame(width: 9, height: 9).padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Still on the clock for \(other.job.name). Click to open it.")
                .accessibilityLabel("\(other.job.name) is also on the clock")
            }
            if c.isClockedIn {
                if !besideRing {
                    Live(ticker: c.ticker) {
                        Text(Fmt.stopwatch(c.runningSeconds)).num(14, .semibold).opacity(c.isPaused ? 0.6 : 1)
                    }
                }
                Button {
                    c.togglePause()
                    Task { await account.syncNow() }
                } label: { Image(systemName: c.isPaused ? "play.fill" : "pause.fill").font(.system(size: 11)) }
                    .buttonStyle(RoundButton(size: 30))
                    .help(c.isPaused ? "Resume" : "Pause")
                    .accessibilityLabel(c.isPaused ? "Resume" : "Pause")
            }
            Button(c.isClockedIn ? "Clock out" : c.isClockedInAnywhere && !besideRing ? "Clock in here too" : "Clock in") {
                if c.isClockedIn { c.clockOut() } else { c.clockIn() }
                Task { await account.syncNow() }
            }
            .buttonStyle(PillButton(kind: c.isClockedIn ? .solid : .tinted(JobPalette.color(c.job.colorIndex)), height: 32))
            .help(c.job.name)
        }
        .foregroundStyle(.white)
        .fixedSize()
    }
}

/// Always on screen. Sync once stopped for seven weeks without a word;
/// whatever state it is in, this says so.
struct SyncLine: View {
    @EnvironmentObject var account: CloudAccount
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Circle().fill(colour).frame(width: 8, height: 8)
                Text(text).type(12, .semibold).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8).frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(account.lastError ?? "Your account")
    }
    private var colour: Color {
        guard case .ready = account.state else { return account.signInLapsed ? Ink.coral : Color(red: 0.62, green: 0.69, blue: 0.85) }
        return account.lastError == nil ? Ink.mint : Ink.amber
    }
    private var text: String {
        switch account.state {
        case .signedOut: return account.signInLapsed ? "Sync stopped. Sign in" : "Not syncing. Sign in"
        case .needsInvite: return "Enter your invite code"
        case .ready:
            if account.lastError == nil { return "Synced" }
            return account.waiting > 0 ? "\(account.waiting) waiting to sync" : "Not synced. Retrying"
        }
    }
}
