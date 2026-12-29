import Foundation

/// One row of the exported timesheet. Built once and shared by the image and
/// the spreadsheet so the two can never disagree.
struct TimesheetRow: Identifiable {
    var id: Date { date }
    let date: Date
    let start: Date?
    let end: Date?
    let spanMinutes: Int?
    let workedMinutes: Int
    let adjusted: Bool
    let basePay: Decimal
    /// Keyed by extra name, only the ones present on this day.
    let extras: [String: Decimal]
    let total: Decimal
    let note: String
}

struct TimesheetData {
    let period: PayPeriod
    let settings: Settings
    /// Whose timesheet this is: the rate, pay type and currency come from here.
    let job: Job
    let summary: PeriodSummary
    /// Column order for extras, stable across the image and the spreadsheet.
    let extraNames: [String]
    let rows: [TimesheetRow]
    let generatedAt: Date

    var currencyCode: String { job.currencyCode }

    var personName: String {
        settings.yourName.trimmingCharacters(in: .whitespaces).isEmpty
            ? "—" : settings.yourName
    }

    var rateLine: String {
        "\(Fmt.plain(job.rate)) \(job.currencyCode) \(job.payType.ratePerLabel)"
    }

    var unitsLine: String {
        switch job.payType {
        case .hourly:  return "\(Fmt.units(summary.units)) hours"
        case .daily:   return "\(Fmt.units(summary.units)) days"
        case .monthly: return "\(Fmt.units(summary.units)) months"
        }
    }

    static func build(period: PayPeriod,
                      days: [DayEntry],
                      settings: Settings,
                      job: Job,
                      summary: PeriodSummary,
                      calendar: Calendar = .current,
                      generatedAt: Date = Date()) -> TimesheetData {

        var extraNames: [String] = []
        for day in days {
            for extra in day.extras where !extraNames.contains(extra.name) {
                extraNames.append(extra.name)
            }
        }

        let rows = days
            .sorted { $0.date < $1.date }
            .map { day -> TimesheetRow in
                var extras: [String: Decimal] = [:]
                for extra in day.extras {
                    extras[extra.name, default: 0] += extra.amount
                }
                return TimesheetRow(
                    date: day.date,
                    start: day.start,
                    end: day.end,
                    spanMinutes: day.spanMinutes,
                    workedMinutes: day.workedMinutes,
                    adjusted: day.overrideDiffersFromSpan,
                    basePay: PayMath.round(PayMath.basePay(for: day, job: job, calendar: calendar), places: 2),
                    extras: extras,
                    total: PayMath.round(PayMath.dayTotal(for: day, job: job, calendar: calendar), places: 2),
                    note: day.note
                )
            }

        return TimesheetData(
            period: period,
            settings: settings,
            job: job,
            summary: summary,
            extraNames: extraNames,
            rows: rows,
            generatedAt: generatedAt
        )
    }

    // MARK: Spreadsheet

    func makeSheet() -> XLSheet {
        var rowsOut: [[XLCell]] = []

        rowsOut.append([.text("TIMESHEET", .title)])
        rowsOut.append([.text("Name", .bold), .text(personName)])
        rowsOut.append([.text("Period", .bold), .text(Fmt.periodRangeLong(period))])
        rowsOut.append([.text("Pay type", .bold), .text(job.payType.label)])
        rowsOut.append([.text("Rate", .bold), .number(job.rate, .money),
                        .text("\(currencyCode) \(job.payType.ratePerLabel)")])
        rowsOut.append([.text("Generated", .bold), .text(Fmt.monthDayYear.string(from: generatedAt))])
        rowsOut.append([])

        // Header
        var header: [XLCell] = [
            .text("Date", .header), .text("Day", .header),
            .text("In", .header), .text("Out", .header),
            .text("Span (h)", .header), .text("Worked (h)", .header),
            .text("Adjusted", .header), .text("Pay (\(currencyCode))", .header)
        ]
        for name in extraNames { header.append(.text("\(name) (\(currencyCode))", .header)) }
        header.append(.text("Day total (\(currencyCode))", .header))
        header.append(.text("Note", .header))
        rowsOut.append(header)

        // Days
        for row in rows {
            var cells: [XLCell] = [
                .text(Fmt.isoDay.string(from: row.date)),
                .text(Fmt.weekday.string(from: row.date)),
                .text(Fmt.time(row.start)),
                .text(Fmt.time(row.end)),
                row.spanMinutes.map { XLCell.number(decimalHours($0)) } ?? .empty,
                .number(decimalHours(row.workedMinutes)),
                .text(row.adjusted ? "yes" : ""),
                .number(row.basePay, .money)
            ]
            for name in extraNames {
                if let amount = row.extras[name] {
                    cells.append(.number(amount, .money))
                } else {
                    cells.append(.empty)
                }
            }
            cells.append(.number(row.total, .money))
            cells.append(.text(row.note))
            rowsOut.append(cells)
        }

        // Totals. The blanks carry the border style too, or the rule above the
        // totals row breaks wherever a cell happens to be empty.
        let gap = XLCell(value: .empty, style: .textTotal)
        var totals: [XLCell] = [
            .text("TOTAL", .textTotal), gap, gap, gap,
            gap,
            .number(summary.workedHours, .numberTotal),
            gap,
            .number(summary.basePay, .moneyTotal)
        ]
        for name in extraNames {
            let amount = summary.extras.first { $0.name == name }?.amount ?? 0
            totals.append(.number(amount, .moneyTotal))
        }
        totals.append(.number(summary.total, .moneyTotal))
        totals.append(gap)
        rowsOut.append(totals)

        // Summary block
        rowsOut.append([])
        rowsOut.append([.text("SUMMARY", .bold)])
        rowsOut.append([.text("Days worked"), .number(Decimal(summary.daysWorked))])
        rowsOut.append([.text("Hours worked"), .number(summary.workedHours)])
        rowsOut.append([.text("Billable units"), .number(PayMath.round(summary.units, places: 4)),
                        .text(job.payType.unitNoun + "s")])
        rowsOut.append([.text("Rate"), .number(job.rate, .money),
                        .text("\(currencyCode) \(job.payType.ratePerLabel)")])
        rowsOut.append([.text("Base pay"), .number(summary.basePay, .money)])
        for extra in summary.extras {
            rowsOut.append([
                .text("\(extra.name) (\(extra.count) day\(extra.count == 1 ? "" : "s"))"),
                .number(extra.amount, .money)
            ])
        }
        rowsOut.append([.text("AMOUNT DUE", .textTotal), .number(summary.total, .moneyTotal)])

        var widths: [Double] = [12, 6, 7, 7, 10, 12, 10, 14]
        widths.append(contentsOf: extraNames.map { _ in 14.0 })
        widths.append(16)
        widths.append(26)

        return XLSheet(name: "Timesheet", columnWidths: widths, rows: rowsOut)
    }

    private func decimalHours(_ minutes: Int) -> Decimal {
        PayMath.round(Decimal(minutes) / 60, places: 2)
    }
}
