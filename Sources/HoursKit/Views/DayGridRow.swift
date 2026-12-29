import SwiftUI
import AppKit

/// Column widths. The shift strip takes what is left over, and steps aside
/// when a narrow window or many extras leave too little for it to be read.
struct DayGridMetrics: Equatable {
    static let spacing: CGFloat = 10, inset: CGFloat = 18
    static let date: CGFloat = 92, time: CGFloat = 86, worked: CGFloat = 78
    static let extra: CGFloat = 92, total: CGFloat = 86, clear: CGFloat = 22
    var track: CGFloat = 200

    init(width: CGFloat, extras: Int) {
        let n = CGFloat(extras), gaps = Self.spacing * (6 + n)
        let fixed = Self.date + Self.time * 2 + Self.worked + Self.extra * n + Self.total + Self.clear
        let left = width - Self.inset * 2 - fixed - gaps
        track = left < 210 ? 0 : min(420, left * 0.6)
    }
}

/// One day, editable in place. Every field on the row writes straight through
/// to the store — there is no expand step and no save button, which is what
/// made the old popover layout misbehave.
struct DayGridRow: View {
    @EnvironmentObject var c: StoreController
    let day: DayEntry
    let metrics: DayGridMetrics

    @State private var draft: DayEntry
    @State private var workedText: String = ""
    @State private var loaded = false
    @FocusState private var workedFocused: Bool

    init(day: DayEntry, metrics: DayGridMetrics = .init(width: 1072, extras: 1)) {
        self.day = day
        self.metrics = metrics
        _draft = State(initialValue: day)
    }

    private var isToday: Bool { Calendar.current.isDateInToday(draft.date) }
    private var isFuture: Bool { draft.date > Calendar.current.startOfDay(for: Date()) }
    private var isWeekend: Bool {
        Calendar.current.isDateInWeekend(draft.date)
    }
    private var clockRunningHere: Bool {
        guard let clock = c.activeClock else { return false }
        return Calendar.current.isDate(clock.startedAt, inSameDayAs: draft.date)
    }

    var body: some View {
        HStack(spacing: DayGridMetrics.spacing) {
            dateCell
            if metrics.track > 0 {
                Track(draft: $draft, color: JobPalette.color(c.job.colorIndex), live: liveRange)
                    .frame(width: metrics.track)
            }
            OptionalTimeField(value: $draft.start, day: draft.date, defaultHour: 9)
                .frame(width: DayGridMetrics.time, alignment: .leading)
            OptionalTimeField(value: $draft.end, day: draft.date, defaultHour: 17)
                .frame(width: DayGridMetrics.time, alignment: .leading)
            workedCell
            ForEach(c.job.extras) { extra in
                ExtraCell(definition: extra, draft: $draft)
                    .frame(width: DayGridMetrics.extra, alignment: .leading)
            }
            TextField("", text: $draft.note, prompt: Text("Note").foregroundStyle(.white.opacity(0.45)))
                .textFieldStyle(WellField())
                .type(12)
                .accessibilityLabel("Note")
                .help(draft.note)
                .frame(maxWidth: .infinity)
            if let monday = StoreController.mondayAfter(draft.date) {
                // On every weekend day, so it can be found before there is
                // anything to move. With nothing to move it says why.
                Button("→ Mon") {
                    if draft.isWorked { c.countOnMonday(draft.date, jobID: draft.jobID) }
                    else { c.explainNoMove(draft.date, jobID: draft.jobID) }
                }
                    .opacity(draft.isWorked ? 1 : 0.55)
                    .buttonStyle(PillButton(kind: .line, height: 26))
                    .fixedSize()
                    .help("Count this day's work on \(StoreController.dayName(monday)) instead")
                    .accessibilityLabel("Count \(Fmt.shortDay.string(from: draft.date)) on Monday")
            }
            totalCell
            clearButton
        }
        .padding(.horizontal, DayGridMetrics.inset)
        .padding(.vertical, 4)
        .background(isToday ? Color.white.opacity(0.07) : .clear)
        .onAppear {
            if !loaded {
                // Exactly what is stored, nothing invented. Seeding a blank day
                // with default extras here would make merely looking at the
                // period record all fourteen days.
                draft = day
                syncWorkedText()
                loaded = true
            }
        }
        // The store can change without this row having touched it — clocking
        // out writes into a day, and so does the menu bar item. Without this
        // the row goes on rendering the copy it took when it first appeared,
        // and a finished session never shows up.
        .onChange(of: day) { _, incoming in
            guard loaded, incoming != draft else { return }
            draft = incoming
            if !workedFocused { syncWorkedText() }
        }
        .onChange(of: draft) { old, new in
            // Only typing counts as an edit, not a day arriving from the store.
            guard loaded, new != day else { return }
            // The first time a day gets worked time, tick the extras marked
            // "on by default". Once only, and never on a day being cleared.
            if !old.isWorked, new.isWorked, new.extras.isEmpty {
                let defaults = c.defaultExtras()
                if !defaults.isEmpty {
                    draft.extras = defaults
                    return // re-enters with the extras attached, then persists
                }
            }
            persist(new)
        }
        .onChange(of: workedText) { _, _ in commitWorked() }
        // Editing a clock time changes the span, so the worked field follows it
        // unless a figure was deliberately typed in.
        .onChange(of: draft.start) { _, _ in syncIfTracking() }
        .onChange(of: draft.end) { _, _ in syncIfTracking() }
        // Filling the times happens when you leave the field, not on every
        // keystroke — otherwise typing "5" towards "5.5" would rewrite the
        // field underneath you.
        .onChange(of: workedFocused) { _, focused in
            // Show the figure that was kept, not the raw typing.
            if !focused { syncWorkedText() }
        }
    }

    /// The running clock's stretch of this day, for the strip.
    private var liveRange: ClosedRange<Double>? {
        guard let clock = c.activeClock else { return nil }
        let cal = Calendar.current, midnight = cal.startOfDay(for: draft.date), now = Date()
        guard let next = cal.date(byAdding: .day, value: 1, to: midnight), clock.startedAt < next, now > midnight else { return nil }
        let from = max(0, clock.startedAt.timeIntervalSince(midnight) / 3600)
        return from...max(from, min(24, now.timeIntervalSince(midnight) / 3600))
    }

    // MARK: Cells

    private var dateCell: some View {
        HStack(spacing: 5) {
            Text(Fmt.shortDay.string(from: draft.date))
                .num(13, .semibold)
                .foregroundStyle(isToday ? Ink.amber : isFuture || isWeekend ? Ink.faint : .white)
            if clockRunningHere {
                Image(systemName: "record.circle")
                    .font(.system(size: 9))
                    .foregroundStyle(Ink.coral)
                    .help("The clock is running on this day")
            }
            // A day can hold hours for more than one employer, and this tab
            // only shows one of them. Without this a day you worked would look
            // blank here, which is exactly how hours get entered twice.
            ForEach(elsewhere, id: \.id) { other in
                Circle()
                    .fill(JobPalette.color(other.colorIndex))
                    .frame(width: 5, height: 5)
                    .help("Also worked for \(other.name) on this day")
            }
        }
        .frame(width: DayGridMetrics.date, alignment: .leading)
    }

    /// The other employers with hours on this date.
    private var elsewhere: [Job] {
        c.otherJobsWorking(on: draft.date, excluding: draft.jobID)
    }

    private var workedCell: some View {
        HStack(spacing: 3) {
            TextField("", text: $workedText, prompt: Text("0.00").foregroundStyle(.white.opacity(0.35)))
                .textFieldStyle(WellField(marked: draft.overrideDiffersFromSpan))
                .num(12)
                .accessibilityLabel("Hours")
                .frame(width: 58)
                .focused($workedFocused)
            if draft.overrideDiffersFromSpan {
                Image(systemName: "pencil.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Ink.amber)
                    .help("Set by hand. Clock in to clock out is \(Fmt.hours(draft.spanMinutes ?? 0)).")
            } else if draft.hasOverride {
                Button {
                    draft.workedMinutesOverride = nil
                    syncWorkedText()
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Ink.faint)
                }
                .buttonStyle(.plain)
                .help("Follow the clock times again")
            }
        }
        .frame(width: DayGridMetrics.worked, alignment: .leading)
    }

    private var totalCell: some View {
        Text(draft.hasAnyData || clockRunningHere
             ? Fmt.money(c.liveDayTotal(for: draft), code: c.job.currencyCode)
             : "–")
            .num(13, draft.isWorked ? .semibold : .medium)
            .foregroundStyle(draft.isWorked || clockRunningHere ? .white : Ink.faint)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(width: DayGridMetrics.total, alignment: .trailing)
    }

    /// Wipes the row back to empty. Only offered on days that hold something,
    /// so there is nothing to hit by accident on the blank ones.
    @ViewBuilder
    private var clearButton: some View {
        if draft.hasAnyData {
            Button {
                clearRow()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Ink.faint)
                    .frame(width: DayGridMetrics.clear, height: 24)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Clear \(Fmt.shortDay.string(from: draft.date))")
            .buttonStyle(.plain)
            .help("Clear \(Fmt.shortDay.string(from: draft.date))")
            .frame(width: DayGridMetrics.clear)
        } else {
            Color.clear.frame(width: DayGridMetrics.clear, height: 1)
        }
    }

    private func clearRow() {
        draft = DayEntry(jobID: draft.jobID, date: draft.date)
        workedText = ""
        c.clearDay(draft.date)
    }

    // MARK: Worked hours

    private func syncIfTracking() {
        guard loaded, !workedFocused, draft.workedMinutesOverride == nil else { return }
        syncWorkedText()
    }

    private func syncWorkedText() {
        if let o = draft.workedMinutesOverride {
            workedText = Fmt.hours(o)
        } else if let span = draft.spanMinutes {
            workedText = Fmt.hours(span)
        } else {
            workedText = ""
        }
    }

    private func commitWorked() {
        guard loaded else { return }
        let trimmed = workedText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            if draft.workedMinutesOverride != nil { draft.workedMinutesOverride = nil }
            return
        }
        guard let minutes = Fmt.parseDurationMinutes(trimmed) else { return }
        // Only record an override when it disagrees with the clock times, so a
        // day is not marked as hand-edited just for being looked at.
        if let span = draft.spanMinutes, span == minutes {
            if draft.workedMinutesOverride != nil { draft.workedMinutesOverride = nil }
        } else if draft.workedMinutesOverride != minutes {
            draft.workedMinutesOverride = max(0, minutes)
        }
    }

    private func persist(_ entry: DayEntry) {
        if entry.hasAnyData {
            c.upsert(entry)
        } else {
            c.clearDay(entry.date)
        }
    }
}

// MARK: - Extra

/// A checkbox for one extra, with the amount editable per day once it is on.
private struct ExtraCell: View {
    let definition: ExtraDefinition
    @Binding var draft: DayEntry

    @State private var amountText = ""

    private var index: Int? {
        draft.extras.firstIndex { $0.definitionID == definition.id }
    }

    var body: some View {
        HStack(spacing: 4) {
            Toggle("", isOn: Binding(
                get: { index != nil },
                set: { on in
                    if on {
                        guard index == nil else { return }
                        draft.extras.append(ExtraApplied(definitionID: definition.id,
                                                         name: definition.name,
                                                         amount: definition.defaultAmount))
                        amountText = Fmt.plain(definition.defaultAmount)
                    } else if let i = index {
                        draft.extras.remove(at: i)
                    }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel(definition.name)

            if index != nil {
                TextField("", text: $amountText)
                    .textFieldStyle(WellField())
                    .num(12)
                    .accessibilityLabel("\(definition.name) amount")
                    .frame(width: 58)
                    .onChange(of: amountText) { _, new in
                        guard let value = Fmt.parseDecimal(new), let i = index else { return }
                        if draft.extras[i].amount != value { draft.extras[i].amount = value }
                    }
            } else {
                Text(Fmt.plain(definition.defaultAmount))
                    .num(12)
                    .foregroundStyle(Ink.faint)
            }
        }
        .onAppear {
            amountText = index.map { Fmt.plain(draft.extras[$0].amount) }
                ?? Fmt.plain(definition.defaultAmount)
        }
    }
}
