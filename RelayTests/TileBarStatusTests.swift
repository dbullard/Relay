import XCTest
@testable import Relay

@MainActor
final class TileBarStatusTests: XCTestCase {
    private func on(_ title: String = "Lights") -> ButtonBarState { ButtonBarState(title: title, isOn: true, failed: false) }
    private func failed(_ title: String) -> ButtonBarState { ButtonBarState(title: title, isOn: false, failed: true) }
    private let off = ButtonBarState(title: "Off", isOn: false, failed: false)

    private func music(_ playback: MusicPlaybackState, _ title: String? = nil, fading: Bool = false, failed: Bool = false) -> MusicBarState {
        MusicBarState(playback: playback, trackTitle: title, isFading: fading, failed: failed)
    }

    private func status(_ buttons: [ButtonBarState] = [], _ music: [MusicBarState] = []) -> TileBarStatus {
        TileBarStatus.make(buttons: buttons, music: music)
    }

    func test_buttons() {
        XCTAssertEqual(status([]), .none)
        XCTAssertEqual(status([off, off]), .none)
        XCTAssertEqual(status([on(), off, on()]), .info("2 on"))
    }

    func test_music() {
        XCTAssertEqual(status([], [music(.playing, "Morning Light")]), .info("Morning Light"))
        XCTAssertEqual(status([], [music(.paused, "Morning Light")]), .info("Paused"))
        XCTAssertEqual(status([], [music(.playing, "Morning Light", fading: true)]), .info("Fading out"))
        XCTAssertEqual(status([], [music(.stopped, "Morning Light")]), .none)
        XCTAssertEqual(status([], [music(.playing, nil)]), .none)
        XCTAssertEqual(status([], [music(.playing, "  ")]), .none)
    }

    func test_buttonsAndMusic() {
        XCTAssertEqual(status([on(), on()], [music(.playing, "Morning Light")]), .info("2 on, Morning Light"))
    }

    func test_failure_alwaysWins() {
        XCTAssertEqual(status([failed("Stream Slate"), on(), on()], [music(.playing, "Morning Light")]), .failure("Stream Slate didn't run"))
        XCTAssertEqual(status([failed("A"), failed("B")]), .failure("2 commands didn't run"))
        XCTAssertEqual(status([failed("")]), .failure("A command didn't run"))
        XCTAssertEqual(status([], [music(.playing, "Morning Light", failed: true)]), .failure("Music command didn't run"))
        XCTAssertEqual(status([failed("A")], [music(.playing, failed: true)]), .failure("2 commands didn't run"))
    }

    func test_countsOnlyToggleAndSPLLogging() {
        let store = ButtonRuntimeStore(center: NotificationCenter())
        let sources: [ButtonModuleStateSource] = [.none, .toggle, .splLogging, .liveMode, .running, .success, .selectedTab]
        let buttons = sources.map { source in
            var button = ButtonConfig(title: "\(source)")
            button.statePresentation.source = source
            return button
        }
        let module = DashboardModuleModel(kind: .button(ButtonModuleModel(buttons: buttons)), order: 0)
        for button in buttons {
            let state = store.state(moduleNodeId: module.id, buttonId: button.id)
            state.isToggleOn = true
            state.finish(failure: nil)
        }
        let tile = DashboardTileModel(name: "Stream", kind: .empty, modules: [module], offset: .zero)
        let states = ButtonBarState.all(in: tile, store: store, isLogging: true)
        XCTAssertEqual(states.filter(\.isOn).map(\.title), ["toggle", "splLogging"])
        XCTAssertFalse(states.contains(where: \.failed))
        XCTAssertEqual(ButtonBarState.all(in: tile, store: store, isLogging: false).filter(\.isOn).map(\.title), ["toggle"])
    }

    func test_failedButton_usesTheTitleItShows() {
        let store = ButtonRuntimeStore(center: NotificationCenter())
        var button = ButtonConfig(title: "Stream")
        button.statePresentation.source = .toggle
        button.statePresentation.activeTitle = "Stop Stream"
        let module = DashboardModuleModel(kind: .button(ButtonModuleModel(buttons: [button])), order: 0)
        let state = store.state(moduleNodeId: module.id, buttonId: button.id)
        state.isToggleOn = true
        state.finish(failure: "No reply")
        let tile = DashboardTileModel(name: "Stream", kind: .empty, modules: [module], offset: .zero)
        XCTAssertEqual(
            ButtonBarState.all(in: tile, store: store, isLogging: false),
            [ButtonBarState(title: "Stop Stream", isOn: true, failed: true)]
        )
    }
}
