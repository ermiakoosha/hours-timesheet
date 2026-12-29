import Foundation

/// One extra type, totalled across a period.
struct ExtraTotal: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let count: Int
    let amount: Decimal
}

struct PeriodSummary {
    var workedMinutes: Int = 0
    var daysWorked: Int = 0
    /// Whatever the rate is multiplied by: hours, days, or fractions of a month.
    var units: Decimal = 0
    var basePay: Decimal = 0
    var extras: [ExtraTotal] = []
    var extrasTotal: Decimal = 0
    var total: Decimal = 0

    var workedHours: Decimal {
        PayMath.round(Decimal(workedMinutes) / 60, places: 2)
    }
}

/// The only place money is computed. Every view and every export reads from here.
enum PayMath {

    // MARK: Units

    /// How many rate-units one day is worth, under the selected pay type.
    static func units(for day: DayEntry, payType: PayType, calendar: Calendar = .current) -> Decimal {
        switch payType {
        case .hourly:
            return Decimal(day.workedMinutes) / 60

        case .daily:
            return day.isWorked ? 1 : 0

        case .monthly:
            // A worked day is one day's share of its own calendar month, so a
            // full 14-day stretch of a 30-day month pays 14/30 of the rate.
            guard day.isWorked else { return 0 }
            let daysInMonth = calendar.range(of: .day, in: .month, for: day.date)?.count ?? 30
            return Decimal(1) / Decimal(daysInMonth)
        }
    }

    // MARK: Per day

    static func basePay(for day: DayEntry, job: Job, calendar: Calendar = .current) -> Decimal {
        job.rate * units(for: day, payType: job.payType, calendar: calendar)
    }

    static func dayTotal(for day: DayEntry, job: Job, calendar: Calendar = .current) -> Decimal {
        basePay(for: day, job: job, calendar: calendar) + day.extrasTotal
    }

    // MARK: Per period

    static func summary(days: [DayEntry], job: Job, calendar: Calendar = .current) -> PeriodSummary {
        var s = PeriodSummary()
        var extrasByName: [String: (count: Int, amount: Decimal)] = [:]
        var extraOrder: [String] = []

        for day in days {
            s.workedMinutes += day.workedMinutes
            if day.isWorked { s.daysWorked += 1 }
            s.units += units(for: day, payType: job.payType, calendar: calendar)

            for extra in day.extras {
                if extrasByName[extra.name] == nil {
                    extrasByName[extra.name] = (0, 0)
                    extraOrder.append(extra.name)
                }
                extrasByName[extra.name]!.count += 1
                extrasByName[extra.name]!.amount += extra.amount
            }
        }

        s.units = round(s.units, places: 6)
        s.basePay = round(job.rate * s.units, places: 2)
        s.extras = extraOrder.map {
            ExtraTotal(name: $0, count: extrasByName[$0]!.count, amount: round(extrasByName[$0]!.amount, places: 2))
        }
        s.extrasTotal = round(s.extras.reduce(Decimal(0)) { $0 + $1.amount }, places: 2)
        s.total = round(s.basePay + s.extrasTotal, places: 2)
        return s
    }

    // MARK: Rounding

    static func round(_ value: Decimal, places: Int) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, places, .plain)
        return result
    }
}
