import Testing

@testable import faBolus

/// Ported from the old app: `CustomizeListView.canDelete`, the floor behind the "Shown" lists' swipe to
/// hide. A delete that would leave zero items is refused; anything that leaves one is allowed. On the main
/// actor, where the view's static method is isolated.
@MainActor
struct CustomizeListViewGuardTests {
    @Test(arguments: [(1, 1, false), (2, 1, true), (7, 6, true), (7, 7, false)])
    func aDeleteMustLeaveAnItem(count: Int, removing: Int, allowed: Bool) {
        #expect(CustomizeListView.canDelete(currentCount: count, removingCount: removing) == allowed)
    }

    /// Adding an item already shown leaves one of it: the fields screen added "Last bolus" on every tap.
    @Test func addingAnItemTwiceKeepsOne() {
        #expect(CustomizeListView.adding("b", to: ["a"]) == ["a", "b"])
        #expect(CustomizeListView.adding("b", to: ["a", "b"]) == ["a", "b"])
    }

    /// A list saved with repeats shows each item once, in order.
    @Test func aListWithRepeatsShowsEachOnce() {
        #expect(CustomizeListView.unique(["a", "b", "b", "a", "c", "b"]) == ["a", "b", "c"])
    }
}
