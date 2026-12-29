import SwiftUI

/// Render-only. This view is never shown in the panel — it exists to be pushed
/// through ImageRenderer into a PNG, so it is sized in fixed points and uses
/// explicit light colours rather than semantic ones.
struct TimesheetView: View {
    let data: TimesheetData

    private let ink = Color(red: 0.10, green: 0.13, blue: 0.15)
    private let inkSoft = Color(red: 0.36, green: 0.41, blue: 0.44)
    private let rule = Color(red: 0.78, green: 0.78, blue: 0.76)
    private let paper = Color(red: 0.99, green: 0.99, blue: 0.98)
    private let band = Color(red: 0.94, green: 0.94, blue: 0.93)

    private var columnCount: Int { 9 + data.extraNames.count }

    private var notedRows: [TimesheetRow] {
        data.rows.filter { !$0.note.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBlock
            Rectangle().fill(ink).frame(height: 2)
            table
            Rectangle().fill(ink).frame(height: 2)
            summaryBlock
            notesBlock
        }
        .padding(28)
        .frame(width: contentWidth + 56, alignment: .leading)
        .background(paper)
    }

    /// Every cell carries 4pt of padding on each side, so the frame has to
    /// allow 8pt per column or the last one is clipped off the right edge.
    private var contentWidth: CGFloat {
        let columns = colDate + colDay + colTime * 2 + colNum * 2 + colFlag + colMoney
            + CGFloat(data.extraNames.count) * colMoney + colMoney
        return columns + CGFloat(columnCount) * 8
    }

    // Column widths
    private let colDate: CGFloat = 92
    private let colDay: CGFloat = 42
    private let colTime: CGFloat = 54
    private let colNum: CGFloat = 74
    private let colFlag: CGFloat = 64
    private let colMoney: CGFloat = 92

    // MARK: Header

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("TIMESHEET")
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(ink)
                Spacer()
                Text(Fmt.periodRangeLong(data.period))
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ink)
            }

            HStack(alignment: .top, spacing: 34) {
                metaItem("name", data.personName)
                metaItem("pay type", data.job.payType.label)
                metaItem("rate", data.rateLine)
                metaItem("generated", Fmt.monthDayYear.string(from: data.generatedAt))
            }
        }
        .padding(.bottom, 12)
    }

    private func metaItem(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(inkSoft)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(ink)
        }
    }

    // MARK: Table

    private var table: some View {
        VStack(spacing: 0) {
            headerRow
            Rectangle().fill(rule).frame(height: 1)

            ForEach(Array(data.rows.enumerated()), id: \.element.id) { index, row in
                dayRow(row, striped: index % 2 == 1)
                Rectangle().fill(rule.opacity(0.5)).frame(height: 1)
            }

            totalsRow
        }
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            cell("DATE", width: colDate, align: .leading, header: true)
            cell("DAY", width: colDay, align: .leading, header: true)
            cell("IN", width: colTime, align: .trailing, header: true)
            cell("OUT", width: colTime, align: .trailing, header: true)
            cell("SPAN", width: colNum, align: .trailing, header: true)
            cell("WORKED", width: colNum, align: .trailing, header: true)
            cell("ADJ", width: colFlag, align: .trailing, header: true)
            cell("PAY", width: colMoney, align: .trailing, header: true)
            ForEach(data.extraNames, id: \.self) { name in
                cell(name.uppercased(), width: colMoney, align: .trailing, header: true)
            }
            cell("DAY TOTAL", width: colMoney, align: .trailing, header: true)
        }
        .padding(.vertical, 6)
    }

    private func dayRow(_ row: TimesheetRow, striped: Bool) -> some View {
        HStack(spacing: 0) {
            cell(Fmt.isoDay.string(from: row.date), width: colDate, align: .leading)
            cell(Fmt.weekday.string(from: row.date), width: colDay, align: .leading, soft: true)
            cell(Fmt.time(row.start), width: colTime, align: .trailing)
            cell(Fmt.time(row.end), width: colTime, align: .trailing)
            cell(row.spanMinutes.map { Fmt.hours($0) } ?? "—", width: colNum, align: .trailing, soft: true)
            cell(Fmt.hours(row.workedMinutes), width: colNum, align: .trailing, weight: .semibold)
            cell(row.adjusted ? "yes" : "", width: colFlag, align: .trailing, soft: true)
            cell(Fmt.plain(row.basePay), width: colMoney, align: .trailing)
            ForEach(data.extraNames, id: \.self) { name in
                cell(row.extras[name].map { Fmt.plain($0) } ?? "", width: colMoney, align: .trailing)
            }
            cell(Fmt.plain(row.total), width: colMoney, align: .trailing, weight: .semibold)
        }
        .padding(.vertical, 5)
        .background(striped ? band : Color.clear)
    }

    private var totalsRow: some View {
        HStack(spacing: 0) {
            cell("TOTAL", width: colDate, align: .leading, weight: .bold)
            cell("", width: colDay, align: .leading)
            cell("", width: colTime, align: .trailing)
            cell("", width: colTime, align: .trailing)
            cell("", width: colNum, align: .trailing)
            cell(Fmt.units(data.summary.workedHours), width: colNum, align: .trailing, weight: .bold)
            cell("", width: colFlag, align: .trailing)
            cell(Fmt.plain(data.summary.basePay), width: colMoney, align: .trailing, weight: .bold)
            ForEach(data.extraNames, id: \.self) { name in
                let amount = data.summary.extras.first { $0.name == name }?.amount ?? 0
                cell(Fmt.plain(amount), width: colMoney, align: .trailing, weight: .bold)
            }
            cell(Fmt.plain(data.summary.total), width: colMoney, align: .trailing, weight: .bold)
        }
        .padding(.vertical, 7)
    }

    private func cell(_ text: String,
                      width: CGFloat,
                      align: Alignment,
                      header: Bool = false,
                      soft: Bool = false,
                      weight: Font.Weight = .regular) -> some View {
        Text(text)
            .font(.system(size: header ? 9 : 12,
                          weight: header ? .semibold : weight,
                          design: .monospaced))
            .tracking(header ? 0.7 : 0)
            .foregroundStyle(header || soft ? inkSoft : ink)
            .lineLimit(1)
            .frame(width: width, alignment: align)
            .padding(.horizontal, 4)
    }

    // MARK: Summary

    private var summaryBlock: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                summaryLine("Days worked", "\(data.summary.daysWorked)")
                summaryLine("Hours worked", Fmt.units(data.summary.workedHours))
                summaryLine("Billable units", "\(data.unitsLine)")
                summaryLine("Rate", data.rateLine)
            }
            .frame(width: 300, alignment: .leading)

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                amountLine("Base pay", data.summary.basePay)
                ForEach(data.summary.extras) { extra in
                    amountLine("\(extra.name) × \(extra.count)", extra.amount)
                }
                Rectangle().fill(ink).frame(width: 240, height: 1).padding(.vertical, 3)
                HStack(spacing: 14) {
                    Text("AMOUNT DUE")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(1)
                        .foregroundStyle(ink)
                    Text("\(data.currencyCode) \(Fmt.plain(data.summary.total))")
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(ink)
                }
            }
        }
        .padding(.top, 14)
    }

    /// Notes sit under the table rather than in a column, so a long note cannot
    /// stretch the sheet. An adjusted day usually has one, and that is the row
    /// most likely to be queried.
    @ViewBuilder
    private var notesBlock: some View {
        if !notedRows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("NOTES")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(inkSoft)
                    .padding(.bottom, 1)
                ForEach(notedRows) { row in
                    HStack(alignment: .top, spacing: 10) {
                        Text(Fmt.isoDay.string(from: row.date))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(inkSoft)
                        Text(row.note)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(ink)
                        Spacer()
                    }
                }
            }
            .padding(.top, 16)
        }
    }

    private func summaryLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(inkSoft)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(ink)
            Spacer()
        }
    }

    private func amountLine(_ label: String, _ amount: Decimal) -> some View {
        HStack(spacing: 14) {
            Text(label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(inkSoft)
            Text(Fmt.plain(amount))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(ink)
                .frame(width: 96, alignment: .trailing)
        }
    }
}
