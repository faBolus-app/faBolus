import SwiftUI
import faBolusCore

/// A length of time in whole minutes, picked on an hour wheel and a minute wheel as Tandem's Mobi app picks it:
/// every minute in `range` can be chosen. The minute wheel starts at the range's first minute on its first hour and
/// stops at its last minute on its last hour.
struct DurationWheels: View {
    let title: String
    let range: ClosedRange<Int>
    @Binding var minutes: Int

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: formatDuration(TimeInterval(minutes * 60)))
            HStack(spacing: 0) {
                Picker("Hours", selection: hour) {
                    ForEach(range.lowerBound / 60...range.upperBound / 60, id: \.self) { Text("\($0) h").tag($0) }
                }
                Picker("Minutes", selection: minute) {
                    ForEach(minuteChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 120)
        }
    }

    private var minuteChoices: [Int] {
        let hour = minutes / 60
        let first = hour == range.lowerBound / 60 ? range.lowerBound % 60 : 0
        let last = hour == range.upperBound / 60 ? range.upperBound % 60 : 59
        return Array(first...max(first, last))
    }

    // A change on either wheel that leaves the range is brought back into it, as Tandem's picker does.
    private var hour: Binding<Int> {
        Binding(get: { minutes / 60 }, set: { minutes = clamped($0 * 60 + minutes % 60) })
    }
    private var minute: Binding<Int> {
        Binding(get: { minutes % 60 }, set: { minutes = clamped(minutes / 60 * 60 + $0) })
    }

    private func clamped(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }
}
