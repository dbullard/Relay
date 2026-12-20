#if os(macOS)
import XCTest
import SwiftUI
import AppKit
import Combine
@testable import Relay

/// Presses a real Button tile with mouse events, and watches what it sends and draws.
@MainActor
final class ButtonTilePressTests: XCTestCase {
    private let size = CGSize(width: 200, height: 100)
    private let node = UUID()
    private var window: NSWindow!
    private var kinds: [String] = []
    private var fired: AnyCancellable?

    override func setUp() async throws {
        _ = NSApplication.shared
        fired = NotificationCenter.default.publisher(for: TriggerNodeNotifications.fired).sink { [unowned self] note in
            guard note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID == node,
                  let kind = note.userInfo?["eventKind"] as? String else { return }
            kinds.append(kind)
        }
    }

    override func tearDown() async throws {
        fired = nil
        window?.orderOut(nil)
        window = nil
    }

    private func show(_ config: ButtonConfig, pressOnHost: @escaping (ButtonConfig) -> Task<String?, Never>? = { _ in nil }) {
        let view = ButtonModuleView(
            model: ButtonModuleModel(id: node, buttons: [config]), moduleNodeId: node, isLiveMode: true,
            onInternalCommand: { _, _, _ in }, pressOnHost: pressOnHost
        )
        .frame(width: size.width, height: size.height)
        .background(Color.black)
        .environment(\.dashboardIsLANSnapshotRendering, true) // The flat fill: glass can't be read back.
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        wait(0.2)
    }

    private func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint = CGPoint(x: 100, y: 50)) {
        let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        )!
        window.sendEvent(event)
        wait(0.05)
    }

    private func press(holding seconds: TimeInterval = 0) {
        mouse(.leftMouseDown)
        wait(seconds)
        mouse(.leftMouseUp)
        wait(0.1)
    }

    /// Red, green and blue (0–255) near the tile's bottom left, clear of the label.
    private func fill() -> (red: Int, green: Int, blue: Int) {
        let view = window.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / size.width
        let color = rep.colorAt(x: Int(20 * scale), y: Int(80 * scale))!.usingColorSpace(.deviceRGB)!
        return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
    }

    // MARK: - What a press sends

    func testAPressRunsLinkedAutomationsOnceOnRelease() {
        show(ButtonConfig(title: "Go"))
        mouse(.leftMouseDown)
        wait(0.3)
        XCTAssertEqual(kinds, [], "Nothing runs while the button is held down")
        mouse(.leftMouseUp)
        wait(0.1)
        XCTAssertEqual(kinds, ["button.press"])
    }

    /// On a tab from another computer, that computer runs the automation. The button says when it
    /// couldn't.
    func testAPressThatDidntReachTheHostShowsOnTheButton() {
        let button = ButtonConfig(title: "Go")
        var passedOn: [UUID] = []
        show(button) { pressed in
            passedOn.append(pressed.id)
            return Task { "FOH isn\u{2019}t on the network." }
        }
        press()
        wait(0.2)
        XCTAssertEqual(passedOn, [button.id])
        let state = ButtonRuntimeStore.shared.state(moduleNodeId: node, buttonId: button.id)
        XCTAssertEqual(state.errorMessage, "FOH isn\u{2019}t on the network.")
        XCTAssertTrue(state.failedRecently)
    }

    func testSlidingOffTheButtonCancelsThePress() {
        show(ButtonConfig(title: "Go"))
        mouse(.leftMouseDown)
        mouse(.leftMouseDragged, at: CGPoint(x: 100, y: 400))
        mouse(.leftMouseUp, at: CGPoint(x: 100, y: 400))
        wait(0.1)
        XCTAssertEqual(kinds, [])
    }

    func testNothingRunsBeforeThePressIsConfirmed() {
        var config = ButtonConfig(title: "All off")
        config.behavior.requiresConfirmation = true
        show(config)
        press()
        XCTAssertEqual(kinds, [], "Linked automations wait for Run")
        window.attachedSheet.map { window.endSheet($0) }
    }

    func testAToggleRunsLinkedAutomationsOncePerPress() {
        var config = ButtonConfig(title: "Stream")
        config.behavior.interactionMode = .toggle
        show(config)
        press(holding: 0.3)
        XCTAssertEqual(kinds, ["button.press"])
    }

    // MARK: - What it draws

    func testAButtonLightensWhilePressedAndLetsGoWhenThePointerSlidesOff() {
        var config = ButtonConfig(title: "Go")
        config.feedback.animatePress = false // The lighter fill doesn't depend on the animation.
        show(config)
        let resting = fill().red
        mouse(.leftMouseDown)
        wait(0.3)
        XCTAssertGreaterThan(fill().red, resting + 15)
        mouse(.leftMouseDragged, at: CGPoint(x: 100, y: 400))
        wait(0.3)
        XCTAssertEqual(fill().red, resting, accuracy: 4)
        mouse(.leftMouseUp, at: CGPoint(x: 100, y: 400))
    }

    func testAButtonWorksAgainOnceItsCooldownEnds() {
        var config = ButtonConfig(title: "Go")
        config.behavior.cooldownSeconds = 2
        config.feedback.resultBadgeDurationSeconds = 0.25
        show(config)
        press()
        let first = kinds.count
        press()
        XCTAssertEqual(kinds.count, first, "Still cooling down")
        wait(2)
        press()
        XCTAssertGreaterThan(kinds.count, first, "The cooldown is over")
    }

    func testTheGreenResultClearsWithTheBadgeTurnedOff() {
        var config = ButtonConfig(title: "Go")
        config.feedback.showsResultBadge = false
        config.feedback.resultBadgeDurationSeconds = 0.5
        show(config)
        let before = fill()
        press()
        wait(0.2)
        XCTAssertGreaterThan(fill().green, fill().red + 10, "Green just after it worked")
        wait(1)
        let after = fill()
        XCTAssertEqual(after.green, before.green, accuracy: 6)
        XCTAssertEqual(after.red, before.red, accuracy: 6)
    }

    func testASecondPressShowsItsOwnResult() {
        var config = ButtonConfig(title: "Go")
        config.feedback.resultBadgeDurationSeconds = 1.5
        show(config)
        press()
        wait(0.6)
        press()
        wait(0.4)
        XCTAssertGreaterThan(fill().green, fill().red + 10, "The first press must not clear the second one's result")
    }
}
#endif
