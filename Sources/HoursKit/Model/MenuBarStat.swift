import Foundation

/// What the menu bar item shows next to its icon.
public enum MenuBarStat: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The running session only — nothing shown when clocked out.
    case session
    case todayHours
    case todayEarnings
    case weekHours
    case weekEarnings
    case periodHours
    case periodEarnings
    /// Icon only.
    case none

    public var id: String { rawValue }

    var label: String {
        switch self {
        case .session:        return "Current session"
        case .todayHours:     return "Hours today"
        case .todayEarnings:  return "Earned today"
        case .weekHours:      return "Hours this week"
        case .weekEarnings:   return "Earned this week"
        case .periodHours:    return "Hours this period"
        case .periodEarnings: return "Earned this period"
        case .none:           return "Nothing — icon only"
        }
    }

    /// Shown under the picker, and as the menu bar item's tooltip, because the
    /// number on its own does not say what it counts.
    var explanation: String {
        switch self {
        case .session:        return "The clock that is running now. Blank when you are clocked out."
        case .todayHours:     return "Everything worked today, including the clock running now."
        case .todayEarnings:  return "Today's pay, extras included."
        case .weekHours:      return "Everything worked since Monday."
        case .weekEarnings:   return "This week's pay since Monday, extras included."
        case .periodHours:    return "Everything worked in the current two-week period."
        case .periodEarnings: return "The current period's pay, extras included."
        case .none:           return "Just the icon."
        }
    }

    var isMoney: Bool {
        self == .todayEarnings || self == .weekEarnings || self == .periodEarnings
    }
}

/// The Monday-to-Sunday week a date falls in.
///
/// Monday is fixed rather than taken from the locale, so the week does not
/// silently change meaning on a machine set to a Sunday-first region.
enum WeekRange {
    static func containing(_ date: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: today)   // 1 = Sunday
        let daysSinceMonday = (weekday + 5) % 7
        let start = calendar.date(byAdding: .day, value: -daysSinceMonday, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        return (start, end)
    }
}
