import SwiftUI
import AppKit

struct HistoryPane: View {
    @EnvironmentObject var c: StoreController
    /// Called after the period to show has been set, so the window can switch
    /// back to the period pane.
    let onOpenPeriod: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 10) {
                    JobTabs()
                    Text(c.job.cycle == .contract
                         ? "A contract is one running total, so there is one entry. Open it to edit any day."
                         : "Every period that has hours on it. Sent periods stay editable.")
                        .type(13).foregroundStyle(Ink.soft)
                }
                Spacer()
                Headline(value: Fmt.money(overallTotal, code: c.job.currencyCode), note: "recorded overall")
            }
            VStack(spacing: 0) {
                columnHeader
                Rectangle().fill(.white.opacity(0.22)).frame(height: 1).padding(.horizontal, 22)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(c.knownPeriods()) { period in
                            row(for: period)
                            Divider1().padding(.horizontal, 22)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
            .card(16)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    private var overallTotal: Decimal {
        c.knownPeriods().reduce(Decimal(0)) { $0 + c.summary(for: $1).total }
    }

    private var columnHeader: some View {
        HStack(spacing: 12) {
            Text("Period").frame(width: 200, alignment: .leading)
            Text("Hours").frame(width: 70, alignment: .trailing)
            Text("Days").frame(width: 50, alignment: .trailing)
            Text("Extras").frame(width: 90, alignment: .trailing)
            Text("Total").frame(width: 100, alignment: .trailing)
            Text("Status").frame(maxWidth: .infinity, alignment: .leading)
        }
        .type(12)
        .foregroundStyle(Ink.soft)
        .padding(.horizontal, 22)
        .padding(.top, 14).padding(.bottom, 8)
    }

    private func row(for period: PayPeriod) -> some View {
        let summary = c.summary(for: period)
        let record = c.record(for: period)
        let isCurrent = Calendar.current.isDate(period.start, inSameDayAs: c.currentPeriod.start)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.periodRange(period)).num(15, .semibold)
                if isCurrent {
                    Text("Now").type(12, .semibold).foregroundStyle(Ink.amber)
                }
            }
            .frame(width: 200, alignment: .leading)

            Text(Fmt.hours(summary.workedMinutes)).num(14)
                .frame(width: 70, alignment: .trailing)
            Text("\(summary.daysWorked)").num(14)
                .frame(width: 50, alignment: .trailing)
            Text(summary.extrasTotal > 0 ? Fmt.money(summary.extrasTotal, code: c.job.currencyCode) : "–")
                .num(14)
                .foregroundStyle(summary.extrasTotal > 0 ? Color.white : Ink.faint)
                .frame(width: 90, alignment: .trailing)
            Text(Fmt.money(summary.total, code: c.job.currencyCode))
                .num(14, .semibold)
                .frame(width: 100, alignment: .trailing)

            HStack(spacing: 8) {
                if let sentAt = record?.sentAt {
                    Label("Sent \(Fmt.monthDay.string(from: sentAt))", systemImage: "checkmark.circle.fill")
                        .type(13, .semibold).foregroundStyle(Ink.mint)
                } else if summary.daysWorked > 0 {
                    Text("Not sent").type(13).foregroundStyle(Ink.soft)
                }
                if let path = record?.exportFolderPath {
                    Button("Files") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                    .buttonStyle(PillButton(kind: .ghost, height: 28))
                }
                Spacer()
                Button("Open") {
                    c.focusPeriodStart = period.start
                    onOpenPeriod()
                }
                .buttonStyle(PillButton(kind: .line, height: 28))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 9)
    }
}
