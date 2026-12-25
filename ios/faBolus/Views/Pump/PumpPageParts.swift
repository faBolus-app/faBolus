import SwiftUI
import faBolusCore

extension View {
    /// Asks before leaving a pump page with a change that hasn't been saved: the pump keeps what it has, and nothing
    /// else would say so. While nothing is unsaved, Back is the system's own.
    func asksBeforeLeaving(unsaved: Bool) -> some View { modifier(UnsavedChangeQuestion(unsaved: unsaved)) }
}

extension View {
    /// Save, in the same place on every page that changes the pump, open only with a change to save, and what the pump
    /// answered pinned under the page: Save is out of the form, so an answer in it could be scrolled out of sight.
    func savesToPump(
        _ canSave: Bool, title: String = "Save", working: Bool, answer: String?, save: @escaping () -> Void
    ) -> some View {
        modifier(SaveToPump(canSave: canSave, title: title, working: working, answer: answer, save: save))
    }
}

private struct SaveToPump: ViewModifier {
    let canSave: Bool
    let title: String
    let working: Bool
    let answer: String?
    let save: () -> Void

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView().accessibilityLabel("Saving to pump")
                    } else {
                        Button(title, action: save).disabled(!canSave)
                            .accessibilityLabel(title == "Save" ? "Save to pump" : title)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let answer {
                    Text(answer).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(
                            .horizontal
                        )
                        .padding(.bottom, 8)
                }
            }
            .onChange(of: answer) { _, now in
                if let now { AccessibilityNotification.Announcement(now).post() }
            }
    }
}

private struct UnsavedChangeQuestion: ViewModifier {
    let unsaved: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(unsaved)
            .toolbar {
                if unsaved { ToolbarItem(placement: .topBarLeading) { BackButton { asking = true } } }
            }
            .alert("Leave without saving?", isPresented: $asking) {
                Button("Leave", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: {
                Text("The pump keeps what it has now.")
            }
    }
}

/// Stands in for the system's Back where leaving needs a question first.
struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "chevron.backward").fontWeight(.semibold) }
            .accessibilityLabel("Back")
    }
}

/// A whole number to type, or to step by five. What is typed counts once the field is left, so a page keeps its Save or
/// Start closed while `isEditing`: half a number is never sent.
struct NumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 5
    let suffix: String
    var format: (Int) -> String = { "\($0)" }
    var parse: (String) -> Int? = { Int($0) }
    @Binding var isEditing: Bool

    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                Spacer()
                entry
            }
            VStack(alignment: .leading) {
                Text(title)
                entry
            }
        }
    }

    private var entry: some View {
        HStack(spacing: 6) {
            TextField(title, text: $typed)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($focused)
                .frame(minWidth: 44).fixedSize()
                .font(.body.weight(.semibold).monospacedDigit())
                .accessibilityLabel(title).accessibilityValue("\(typed) \(suffix)")
            Text(suffix).foregroundStyle(.secondary).fixedSize()
            Stepper(title, onIncrement: { move(1) }, onDecrement: { move(-1) }).labelsHidden()
        }
        .onAppear { typed = format(value) }
        .onChange(of: value) { _, now in if !focused { typed = format(now) } }
        .onChange(of: focused) { _, now in
            isEditing = now
            if !now { commit() }
        }
        .toolbar {
            if focused {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }
                }
            }
        }
    }

    /// The entry, if it is one the pump takes; anything else goes back to the value before it.
    private func commit() {
        if let entered = parse(typed.trimmingCharacters(in: .whitespaces)), range.contains(entered) { value = entered }
        typed = format(value)
    }

    /// To the next multiple of the step, so an odd value steps onto the round ones.
    private func move(_ direction: Int) {
        focused = false
        value = Self.stepped(value, direction, by: step, in: range)
        typed = format(value)
    }

    static func stepped(_ value: Int, _ direction: Int, by step: Int, in range: ClosedRange<Int>) -> Int {
        let below = Int((Double(value) / Double(step)).rounded(.down)) * step
        let next = direction > 0 ? below + step : (below == value ? value - step : below)
        return min(max(next, range.lowerBound), range.upperBound)
    }
}
