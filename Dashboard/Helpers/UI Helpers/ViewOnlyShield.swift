//
//  ViewOnlyShield.swift
//  Relay
//
//  Lies over a tab that is only watched: lists still scroll, nothing else reaches the tiles.
//

import SwiftUI

enum ViewOnlyScroll {
    /// Where a list ends up after a finger moved by `translation`, kept inside its content.
    static func offset(
        from start: CGPoint, translation: CGPoint, content: CGSize, visible: CGSize
    ) -> CGPoint {
        func moved(_ start: CGFloat, _ by: CGFloat, _ content: CGFloat, _ visible: CGFloat) -> CGFloat {
            min(max(start - by, 0), max(content - visible, 0))
        }
        return CGPoint(
            x: moved(start.x, translation.x, content.width, visible.width),
            y: moved(start.y, translation.y, content.height, visible.height))
    }
}

#if os(macOS)
struct ViewOnlyShield: NSViewRepresentable {
    var onTap: () -> Void = {}
    /// Touch only.
    var onDoubleTap: () -> Void = {}

    func makeNSView(context: Context) -> ShieldView { ShieldView() }
    func updateNSView(_ nsView: ShieldView, context: Context) { nsView.onTap = onTap }

    final class ShieldView: NSView {
        var onTap: () -> Void = {}

        /// True while the canvas looks for the list under the pointer. That happens before the
        /// scroll becomes the app's current event.
        static var isLookingForAList = false

        /// The event being handled. Tests set it.
        var currentEventType: () -> NSEvent.EventType? = { NSApp?.currentEvent?.type }

        override func hitTest(_ point: NSPoint) -> NSView? {
            if Self.isLookingForAList || currentEventType() == .scrollWheel { return nil }
            return super.hitTest(point)
        }

        // A click ends here instead of going on to the views around the canvas.
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { onTap() }
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
#else
struct ViewOnlyShield: UIViewRepresentable {
    var onTap: () -> Void = {}
    var onDoubleTap: () -> Void = {}

    func makeUIView(context: Context) -> ShieldView { ShieldView() }
    func updateUIView(_ uiView: ShieldView, context: Context) {
        uiView.onTap = onTap
        uiView.onDoubleTap = onDoubleTap
    }

    final class ShieldView: UIView, UIGestureRecognizerDelegate {
        var onTap: () -> Void = {}
        var onDoubleTap: () -> Void = {}
        /// The list a drag started on, for as long as the finger is down.
        private weak var list: UIScrollView?
        private var start = CGPoint.zero
        private var isFindingList = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isAccessibilityElement = false
            let drag = UIPanGestureRecognizer(target: self, action: #selector(scroll(_:)))
            // Two fingers move the canvas.
            drag.maximumNumberOfTouches = 1
            drag.delegate = self
            addGestureRecognizer(drag)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.delegate = self
            addGestureRecognizer(tap)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.delegate = self
            addGestureRecognizer(doubleTap)
        }

        @objc private func tapped() { onTap() }
        @objc private func doubleTapped() { onDoubleTap() }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            !isFindingList && super.point(inside: point, with: event)
        }

        @objc private func scroll(_ drag: UIPanGestureRecognizer) {
            switch drag.state {
            case .began:
                list = listUnderFinger(drag)
                start = list?.contentOffset ?? .zero
            case .changed:
                guard let list else { return }
                list.contentOffset = ViewOnlyScroll.offset(
                    from: start, translation: drag.translation(in: list), content: list.contentSize, visible: list.bounds.size)
            default:
                list = nil
            }
        }

        private func listUnderFinger(_ drag: UIPanGestureRecognizer) -> UIScrollView? {
            guard let window else { return nil }
            isFindingList = true
            defer { isFindingList = false }
            var view = window.hitTest(drag.location(in: window), with: nil)
            while let current = view {
                if let list = current as? UIScrollView { return list }
                view = current.superview
            }
            return nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}
#endif
