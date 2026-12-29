import Foundation

/// Shared formatters. Cached because building a DateFormatter is expensive and
/// these run on every row of every redraw.
public enum Fmt {

    // MARK: Dates

    static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "Mon 17"
    static let shortDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE d"
        return f
    }()

    /// "Mon"
    static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE"
        return f
    }()

    /// "Aug 11"
    static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    /// "Aug 11, 2026"
    static let monthDayYear: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    static let year: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy"
        return f
    }()

    /// 24-hour, so columns stay the same width and there is no AM/PM ambiguity.
    public static let clockTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date?) -> String {
        guard let date else { return "—" }
        return clockTime.string(from: date)
    }

    static func periodRange(_ period: PayPeriod) -> String {
        "\(monthDay.string(from: period.start)) – \(monthDay.string(from: period.end))"
    }

    static func periodRangeLong(_ period: PayPeriod) -> String {
        "\(monthDayYear.string(from: period.start)) – \(monthDayYear.string(from: period.end))"
    }

    static func periodFolderName(_ period: PayPeriod) -> String {
        "\(isoDay.string(from: period.start))_to_\(isoDay.string(from: period.end))"
    }

    // MARK: Durations

    /// Minutes as decimal hours, e.g. 185 -> "3.08"
    static func hours(_ minutes: Int) -> String {
        let value = (Double(minutes) / 60.0 * 100).rounded() / 100
        return String(format: "%.2f", value)
    }

    /// Minutes as h:mm, e.g. 185 -> "3:05"
    public static func hoursMinutes(_ minutes: Int) -> String {
        let m = max(0, minutes)
        return "\(m / 60):" + String(format: "%02d", m % 60)
    }

    /// Seconds as h:mm:ss, for the running clock.
    public static func stopwatch(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return "\(s / 3600):" + String(format: "%02d:%02d", (s % 3600) / 60, s % 60)
    }

    // MARK: Money

    static func money(_ value: Decimal, code: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.locale = Locale.current
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 2
        return f.string(from: value as NSDecimalNumber) ?? "\(code) \(plain(value))"
    }

    /// Unadorned 2dp, for spreadsheet cells and tight columns.
    static func plain(_ value: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.locale = Locale(identifier: "en_US_POSIX")
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 2
        return f.string(from: value as NSDecimalNumber) ?? "0.00"
    }

    /// Units can be fractional months, so they need more precision than money.
    static func units(_ value: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.maximumFractionDigits = 4
        f.minimumFractionDigits = 2
        return f.string(from: value as NSDecimalNumber) ?? "0.00"
    }

    /// Parses a typed duration into minutes. Accepts decimal hours ("3.5"),
    /// clock style ("3:30"), and "3h30" / "90m".
    static func parseDurationMinutes(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }

        if t.hasSuffix("m"), let m = Int(t.dropLast()) { return max(0, m) }

        let separators: [Character] = [":", "h"]
        if let sep = separators.first(where: { t.contains($0) }) {
            let parts = t.split(separator: sep, maxSplits: 1, omittingEmptySubsequences: false)
            guard let hours = Int(parts[0].isEmpty ? "0" : String(parts[0])) else { return nil }
            var minutes = 0
            if parts.count > 1 {
                let tail = parts[1].replacingOccurrences(of: "m", with: "")
                if !tail.isEmpty {
                    guard let m = Int(tail) else { return nil }
                    minutes = m
                }
            }
            return max(0, hours * 60 + minutes)
        }

        guard let decimal = parseDecimal(t) else { return nil }
        return max(0, Int((NSDecimalNumber(decimal: decimal).doubleValue * 60).rounded()))
    }

    /// Parses a typed decimal, tolerating a comma decimal separator.
    static func parseDecimal(_ text: String) -> Decimal? {
        let cleaned = text
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "$", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// "Thu 26 Nov, 4:31 am" — a forgotten clock has to say which day it
    /// started, not just the time, or it reads as this morning.
    static func dayAndTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate("EEE d MMM, h:mm a")
        return f.string(from: date)
    }
}
