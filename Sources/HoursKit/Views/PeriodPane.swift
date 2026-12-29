import SwiftUI
import AppKit

struct PeriodPane: View {
    @EnvironmentObject var c: StoreController

    /// nil means the period containing today.
    @State private var viewingStart: Date?
    @State private var banner: Banner?
    /// Which day the contract's "Add day" button puts a row against.
    @State private var addDate: Date = Date()

    private var period: PayPeriod {
        if let viewingStart { return PayPeriod.make(start: viewingStart) }
        return c.currentPeriod
    }

    private var isCurrent: Bool {
        Calendar.current.isDate(period.start, inSameDayAs: c.currentPeriod.start)
    }

    private var summary: PeriodSummary { c.summary(for: period) }

    private var isContract: Bool { c.job.cycle == .contract }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            GeometryReader { geo in
                let metrics = DayGridMetrics(width: geo.size.width, extras: c.job.extras.count)
                VStack(spacing: 0) {
                    columnHeader(metrics)
                    Rectangle().fill(.white.opacity(0.22)).frame(height: 1).padding(.horizontal, DayGridMetrics.inset)
                    grid(metrics)
                }
                .card(16)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            footer
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .onAppear {
            if let focus = c.focusPeriodStart {
                viewingStart = focus
                c.focusPeriodStart = nil
            }
        }
        .onChange(of: c.focusPeriodStart) { _, new in
            guard let new else { return }
            viewingStart = new
            c.focusPeriodStart = nil
        }
        .onChange(of: c.currentPeriod.start) { _, _ in
            // The anchor changed in Settings, so a pinned period may no longer
            // exist on the new cycle.
            viewingStart = nil
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    JobTabs()
                    span
                }
                Spacer(minLength: 0)
                Headline(value: Fmt.money(c.liveTotal(for: period), code: c.job.currencyCode), note: breakdown)
                actions
            }
            // The ring stands in this corner, up into the bar.
            .padding(.trailing, RingClock.size + 6)
            .frame(minHeight: 88)
            ForgottenNotes()
            if c.job.rate == 0 {
                Label("Set your rate in Settings. Every total stays at zero until you do.",
                      systemImage: "exclamationmark.triangle.fill")
                    .type(13, .semibold).foregroundStyle(Ink.amber)
            }
        }
    }

    private var breakdown: String {
        var parts = ["\(Fmt.hours(c.liveWorkedMinutes(for: period))) hours",
                     "\(summary.daysWorked) day\(summary.daysWorked == 1 ? "" : "s")"]
        if summary.extrasTotal > 0 { parts.append("\(Fmt.money(summary.extrasTotal, code: c.job.currencyCode)) extras") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var span: some View {
        HStack(spacing: 10) {
            // A contract has one span and nothing to page through, so the
            // period controls are not there to be pressed at all.
            if isContract {
                title("Contract to date")
                DateField(date: $addDate, parts: .yearMonthDay).frame(width: 104)
                Button { c.addContractDay(addDate, for: c.job) } label: { Image(systemName: "plus") }
                    .buttonStyle(RoundButton(size: 30))
                    .help("Add this day, to put hours against a day you did not clock in on")
                    .accessibilityLabel("Add this day")
            } else {
                Button { viewingStart = period.previous().start } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(RoundButton()).help("Previous period").accessibilityLabel("Previous period")
                title(Fmt.periodRange(period))
                Button { viewingStart = period.next().start } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(RoundButton()).help("Next period").accessibilityLabel("Next period")
                if !isCurrent { Button("Today") { viewingStart = nil }.buttonStyle(PillButton(kind: .line, height: 30)) }
            }
        }
    }

    private func title(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text).num(21, .semibold).tracking(-0.3)
            Text(subtitle).type(12).foregroundStyle(Ink.soft)
        }
        .lineLimit(1)
        .fixedSize()
    }

    private var subtitle: String {
        if isContract {
            var parts: [String] = []
            if summary.daysWorked > 0 {
                parts.append("since \(Fmt.monthDay.string(from: period.start))")
                parts.append("\(summary.daysWorked) day\(summary.daysWorked == 1 ? "" : "s") worked")
            } else {
                parts.append("nothing clocked yet")
            }
            if let record = c.record(for: period) {
                if let sentAt = record.sentAt { parts.append("billed \(Fmt.monthDay.string(from: sentAt))") }
                else if let e = record.lastExportedAt { parts.append("exported \(Fmt.monthDay.string(from: e))") }
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = [Fmt.year.string(from: period.start)]
        if let n = period.dayNumber(for: Date()) { parts.append("Day \(n) of \(PayPeriod.length)") }
        if let record = c.record(for: period) {
            if let sentAt = record.sentAt { parts.append("sent \(Fmt.monthDay.string(from: sentAt))") }
            else if let e = record.lastExportedAt { parts.append("exported \(Fmt.monthDay.string(from: e))") }
        }
        return parts.isEmpty ? "\(PayPeriod.length)-day period" : parts.joined(separator: " · ")
    }

    // MARK: Grid

    private func columnHeader(_ m: DayGridMetrics) -> some View {
        HStack(spacing: DayGridMetrics.spacing) {
            Text("Day").frame(width: DayGridMetrics.date, alignment: .leading)
            if m.track > 0 {
                ZStack {
                    ForEach([(0.25, "6 am"), (0.5, "noon"), (0.75, "6 pm")], id: \.0) { at, name in
                        Text(name).fixedSize()
                            .position(x: m.track * at, y: 8)
                    }
                }
                .frame(width: m.track, height: 16)
            }
            Text("In").frame(width: DayGridMetrics.time, alignment: .leading)
            Text("Out").frame(width: DayGridMetrics.time, alignment: .leading)
            Text("Hours").frame(width: DayGridMetrics.worked, alignment: .leading)
            ForEach(c.job.extras) { extra in
                Text(extra.name).frame(width: DayGridMetrics.extra, alignment: .leading)
            }
            Text("Note").frame(maxWidth: .infinity, alignment: .leading)
            Text("Total").frame(width: DayGridMetrics.total, alignment: .trailing)
            Color.clear.frame(width: DayGridMetrics.clear, height: 1)
        }
        .lineLimit(1)
        .type(12)
        .foregroundStyle(Ink.soft)
        .padding(.horizontal, DayGridMetrics.inset)
        .padding(.top, 12).padding(.bottom, 7)
    }

    private func grid(_ m: DayGridMetrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(c.days(in: period)) { day in
                        VStack(spacing: 0) {
                            DayGridRow(day: day, metrics: m)
                            Divider1().padding(.horizontal, DayGridMetrics.inset)
                        }
                        .id(Calendar.current.startOfDay(for: day.date))
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            // In a short window today would otherwise start out of sight.
            .onAppear { scroll.scrollTo(Calendar.current.startOfDay(for: Date()), anchor: .center) }
        }
    }

    // MARK: Actions and footer

    private var actions: some View {
        HStack(spacing: 8) {
            let sent = c.record(for: period)?.sentAt != nil, nothing = c.recordedDays(in: period).isEmpty
            Button(sent ? (isContract ? "Billed" : "Sent") : (isContract ? "Mark as billed" : "Mark as sent")) {
                c.setSent(period, sent: !sent)
            }
            .buttonStyle(PillButton(kind: sent ? .tinted(Ink.mint) : .line, height: 36))
            .help(sent ? "Click to take the mark off again" : "Puts today's date on this one. Nothing is sent.")
            .disabled(nothing)

            Button("Export") { exportPeriod() }
                .buttonStyle(PillButton(kind: .solid, height: 36))
                .help("Makes the picture and the spreadsheet")
                .disabled(nothing)
        }
        .fixedSize()
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let banner {
                Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(banner.isError ? Ink.amber : Ink.mint)
                Text(banner.message).type(13).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(totalsLine).num(13).foregroundStyle(Ink.soft)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DayGridMetrics.inset)
        .frame(minHeight: 18)
    }

    private var totalsLine: String {
        let code = c.job.currencyCode
        var line = "\(Fmt.hours(summary.workedMinutes))h × \(Fmt.plain(c.job.rate)) \(code) = \(Fmt.money(summary.basePay, code: code))"
        if summary.extrasTotal > 0 {
            line += "  +  \(Fmt.money(summary.extrasTotal, code: code)) extras  =  \(Fmt.money(summary.total, code: code))"
        }
        let onClock = c.liveTotal(for: period) - summary.total
        if onClock > 0 { line += "  +  \(Fmt.money(onClock, code: code)) on the clock now" }
        return line
    }

    private func exportPeriod() {
        let days = c.recordedDays(in: period)
        guard !days.isEmpty else { return }
        do {
            let result = try Exporter.export(period: period, days: days,
                                             settings: c.settings, job: c.job,
                                             summary: c.summary(for: period))
            c.markExported(period, folder: result.folder)
            let delivery = Delivery.deliver(result: result, settings: c.settings, job: c.job, period: period)
            show(Banner(message: delivery.message, isError: false))
        } catch {
            show(Banner(message: "Export failed: \(error.localizedDescription)", isError: true))
        }
    }

    private func show(_ b: Banner) {
        banner = b
        let token = b.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            if banner?.id == token { banner = nil }
        }
    }
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}
