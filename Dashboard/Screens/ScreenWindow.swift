//
//  ScreenWindow.swift
//  Relay
//
//  The window a screen draws in: borderless, covering its whole display (menu bar and Dock
//  too), on every Space, never restored by macOS (Relay reopens it), and closed only by
//  Relay. Taps reach the tiles; keyboard shortcuts and ⌘W do nothing here.
//

#if os(macOS)
import AppKit
import SwiftUI

final class ScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
    override func performClose(_ sender: Any?) {}

    convenience init(screen: NSScreen) {
        self.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        backgroundColor = .black
        hasShadow = false
        setFrame(screen.frame, display: false)
    }

    /// Tears the content down before closing, so nothing keeps observing or drawing.
    func shutDown() {
        contentView = nil
        orderOut(nil)
        close()
    }
}

@MainActor
final class LiveScreenWindowPresenter: ScreenWindowPresenting {
    private var windows: [String: ScreenWindow] = [:]
    private var identifyWindows: [String: NSWindow] = [:]

    func open(display: ScreenDisplayIdentity, makeContent: @escaping () -> AnyView) {
        close(display: display)
        guard let screen = LiveScreenDisplays.screen(for: display) else { return }
        let window = ScreenWindow(screen: screen)
        window.contentView = NSHostingView(rootView: makeContent())
        windows[display.uuid] = window
        // Shown without taking focus from the main window.
        window.orderFrontRegardless()
    }

    func close(display: ScreenDisplayIdentity) {
        windows.removeValue(forKey: display.uuid)?.shutDown()
    }

    func identify(display: ScreenDisplayIdentity) {
        guard let screen = LiveScreenDisplays.screen(for: display) else { return }
        identifyWindows.removeValue(forKey: display.uuid)?.close()
        let size = CGSize(width: min(900, screen.frame.width * 0.8), height: 220)
        let frame = CGRect(
            x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
            width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = NSHostingView(rootView:
            Text(display.name)
                .font(.system(size: 72, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color.black.opacity(0.85)))
        )
        identifyWindows[display.uuid] = window
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak window] in
            guard let window, self?.identifyWindows[display.uuid] === window else { return }
            window.contentView = nil
            window.close()
            self?.identifyWindows[display.uuid] = nil
        }
    }
}
#endif
