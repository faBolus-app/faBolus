import Foundation

// On `FormatStyle`, so `date.formatted(.shortTime(in:))` finds it: `formatted(_:)` is generic over the style.
extension FormatStyle where Self == Date.FormatStyle {
    /// A time of day ("3:41 PM") in `timeZone`. A view passes its environment's time zone: a date's own
    /// `formatted(date:time:)` uses the system's whatever the view's is, which the snapshot tests set.
    static func shortTime(in timeZone: TimeZone) -> Self {
        Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timeZone)
    }
}
