import Foundation

/// Sends the Delete key to the tile inspector's module list after a click on that list,
/// instead of to the canvas, where it deletes the selected tiles.
///
/// Keyboard focus can't decide this: the dashboard's key catcher takes first responder
/// back on every redraw unless a text field holds it. So the list claims Delete when a
/// row is clicked and gives it up on the next click anywhere else.
@MainActor
final class InspectorDeleteRouting {
    static let shared = InspectorDeleteRouting()

    private var owner: UUID?
    private var handler: (() -> Bool)?

    /// The list that will take the next Delete, if any.
    var claimant: UUID? { owner }

    /// `handler` returns true when it deleted something.
    func claim(owner: UUID, handler: @escaping () -> Bool) {
        self.owner = owner
        self.handler = handler
    }

    /// Ends `owner`'s claim; a claim taken since by someone else stays.
    func release(owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        handler = nil
    }

    /// True when the claimant handled the Delete, so the canvas should not delete tiles.
    func performDelete() -> Bool {
        handler?() ?? false
    }
}
