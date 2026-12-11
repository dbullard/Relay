import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Reordering rows by dragging a handle, for lists drawn as plain stacks. A SwiftUI List
/// on macOS claims a press on a row to select rows, so a handle inside one never gets
/// its drop; External Devices (Edit mode) and the tile inspector's module list use this.
enum RowReorder {
    /// Where a row dragged to `pointerY` lands, as an "insert before" offset: the number
    /// of rows whose centre is above the pointer. Rows with no known centre (scrolled out
    /// of view) count as above if they come before every known row.
    static func dropDestination(pointerY: CGFloat, rowMidYs: [CGFloat?]) -> Int {
        guard let firstKnown = rowMidYs.firstIndex(where: { $0 != nil }) else { return 0 }
        var destination = firstKnown
        for index in firstKnown..<rowMidYs.count {
            guard let midY = rowMidYs[index] else { break }
            if pointerY > midY { destination = index + 1 } else { break }
        }
        return destination
    }

    /// Whether dropping the row at `from` before offset `destination` leaves it in place.
    static func isNoOp(from: Int, destination: Int) -> Bool {
        destination == from || destination == from + 1
    }

    /// The row's index once moved, for APIs that take the final position rather than an
    /// "insert before" offset.
    static func finalIndex(from: Int, destination: Int) -> Int {
        destination > from ? destination - 1 : destination
    }
}

/// The drag handle on a reorderable row. `onChanged` gets the vertical distance from the
/// press in points (down is positive); `onEnded` runs on release. Mouse and touchscreen
/// (UPDD sends mouse events) work the same on macOS.
struct RowReorderDragHandle: View {
    var isEnabled = true
    var onChanged: (CGFloat) -> Void
    var onEnded: () -> Void

#if os(iOS)
    @GestureState private var isDragging = false
#endif

    var body: some View {
#if os(macOS)
        AppKitHandle(isEnabled: isEnabled, onChanged: onChanged, onEnded: onEnded)
#else
        Color.clear
            .contentShape(Rectangle())
            // High priority so a drag on the handle moves the row instead of scrolling.
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { value in onChanged(value.translation.height) },
                including: isEnabled ? .all : .none
            )
            // Runs on release and when the system cancels the drag.
            .onChange(of: isDragging) { _, dragging in
                if !dragging { onEnded() }
            }
#endif
    }
}

#if os(macOS)
/// An AppKit view takes the press itself, so the drag starts even where SwiftUI gestures
/// would lose it to an enclosing view.
private struct AppKitHandle: NSViewRepresentable {
    var isEnabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.isEnabled = isEnabled
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.window?.invalidateCursorRects(for: view)
    }

    final class HandleView: NSView {
        var isEnabled = true
        var onChanged: ((CGFloat) -> Void)?
        var onEnded: (() -> Void)?
        private var startY: CGFloat?
        private var isDragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else {
                super.mouseDown(with: event)
                return
            }
            startY = event.locationInWindow.y
            isDragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY else { return }
            // Window coordinates grow upwards; the list grows downwards.
            let translation = startY - event.locationInWindow.y
            if !isDragging, abs(translation) < 3 { return }
            isDragging = true
            onChanged?(translation)
        }

        override func mouseUp(with event: NSEvent) {
            if isDragging { onEnded?() }
            startY = nil
            isDragging = false
        }

        override func resetCursorRects() {
            if isEnabled { addCursorRect(bounds, cursor: .openHand) }
        }
    }
}
#endif
