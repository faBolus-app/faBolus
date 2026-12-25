import SwiftUI

/// Reorder and hide a list of items; at least one stays.
struct CustomizeListView: View {
    let title: String
    let allIDs: [String]
    let label: (String) -> String
    @Binding var order: [String]
    let footer: String
    /// Every row can be hidden, for a list that needn't show anything.
    var mayBeEmpty = false

    /// A delete that would leave no item is refused, except where the list may be empty.
    static func canDelete(currentCount: Int, removingCount: Int) -> Bool { currentCount > removingCount }

    /// Each id once, in order: a list saved with a repeat shows and keeps it once.
    static func unique(_ ids: [String]) -> [String] {
        ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// `ids` with `id` shown last, once, however often it's added.
    static func adding(_ id: String, to ids: [String]) -> [String] { unique(ids + [id]) }

    /// A hidden row, kept apart from the shown row of the same id. With one identity for both, adding an
    /// item moved its button row into "Shown", where it had no controls and every tap added it again.
    private struct HiddenRow: Identifiable {
        let item: String
        var id: String { "hidden." + item }
    }

    var body: some View {
        let shown = Self.unique(order)
        List {
            Section {
                ForEach(shown, id: \.self) { Text(label($0)) }
                    .onMove { from, to in
                        var next = shown
                        next.move(fromOffsets: from, toOffset: to)
                        order = next
                    }
                    .onDelete { offsets in
                        guard mayBeEmpty || Self.canDelete(currentCount: shown.count, removingCount: offsets.count)
                        else { return }
                        var next = shown
                        next.remove(atOffsets: offsets)
                        order = next
                    }
            } header: {
                Text("Shown")
            } footer: {
                Text((footer.isEmpty ? "" : footer + " ") + "Drag to reorder, swipe to hide.")
            }
            let hidden = allIDs.filter { !shown.contains($0) }.map(HiddenRow.init)
            if !hidden.isEmpty {
                Section("Hidden") {
                    ForEach(hidden) { row in
                        Button {
                            order = Self.adding(row.item, to: shown)
                        } label: {
                            Label(label(row.item), systemImage: "plus.circle.fill")
                        }
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(title)
    }
}
