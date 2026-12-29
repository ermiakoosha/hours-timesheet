import Foundation

/// A two-week pay period. Periods tile the calendar forwards and backwards in
/// 14-day steps from the anchor date in Settings.
struct PayPeriod: Identifiable, Hashable {
    static let length = 14

    /// Start of day of the first day.
    let start: Date
    /// Start of day of the last day, inclusive.
    let end: Date

    var id: Date { start }

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        return day >= start && day <= end
    }

    /// Every day the range covers, start of day, in order. For a fortnight
    /// that is fourteen; a contract's range runs from its first day to today,
    /// so this follows the actual span rather than assuming a length.
    func dayDates(calendar: Calendar = .current) -> [Date] {
        var out: [Date] = []
        var day = start
        while day <= end, out.count < 4000 {
            out.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    func next(calendar: Calendar = .current) -> PayPeriod {
        PayPeriod.make(start: calendar.date(byAdding: .day, value: PayPeriod.length, to: start)!,
                       calendar: calendar)
    }

    func previous(calendar: Calendar = .current) -> PayPeriod {
        PayPeriod.make(start: calendar.date(byAdding: .day, value: -PayPeriod.length, to: start)!,
                       calendar: calendar)
    }

    static func make(start: Date, calendar: Calendar = .current) -> PayPeriod {
        let s = calendar.startOfDay(for: start)
        let e = calendar.date(byAdding: .day, value: PayPeriod.length - 1, to: s)!
        return PayPeriod(start: s, end: e)
    }

    /// The period a given date falls in, given the anchor.
    static func containing(_ date: Date, anchor: Date, calendar: Calendar = .current) -> PayPeriod {
        let anchorDay = calendar.startOfDay(for: anchor)
        let day = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: anchorDay, to: day).day ?? 0
        let index = floorDiv(diff, PayPeriod.length)
        let start = calendar.date(byAdding: .day, value: index * PayPeriod.length, to: anchorDay)!
        return make(start: start, calendar: calendar)
    }

    /// Integer division that rounds toward negative infinity, so dates before
    /// the anchor land in the right period instead of being truncated to zero.
    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// Which day of the period a date is, 1-based. nil if outside.
    func dayNumber(for date: Date, calendar: Calendar = .current) -> Int? {
        guard contains(date, calendar: calendar) else { return nil }
        let day = calendar.startOfDay(for: date)
        guard let diff = calendar.dateComponents([.day], from: start, to: day).day else { return nil }
        return diff + 1
    }
}
