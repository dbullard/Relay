import XCTest
@testable import Relay

/// The Music Player's parts that don't need Spotify: links, fades, saved settings, events
/// and the AppleScript text Relay builds.
final class MusicPlayerTests: XCTestCase {

    // MARK: Links and URIs

    func testURIsPassThrough() {
        XCTAssertEqual(SpotifyURI.normalize("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyURI.normalize("  spotify:track:4uLU6hMCjMI75M1A2tKUQC \n"), "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(SpotifyURI.normalize("SPOTIFY:Album:1DFixLWuPkv3KT3TnV35m3"), "spotify:album:1DFixLWuPkv3KT3TnV35m3")
    }

    func testShareLinksBecomeURIs() {
        XCTAssertEqual(
            SpotifyURI.normalize("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123"),
            "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            SpotifyURI.normalize("https://open.spotify.com/intl-de/album/1DFixLWuPkv3KT3TnV35m3"),
            "spotify:album:1DFixLWuPkv3KT3TnV35m3"
        )
        XCTAssertEqual(SpotifyURI.normalize("open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"), "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
    }

    func testOldUserPlaylistFormsBecomePlaylistURIs() {
        XCTAssertEqual(SpotifyURI.normalize("spotify:user:someone:playlist:37i9dQZF1DXcBWIGoYBM5M"), "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(
            SpotifyURI.normalize("https://open.spotify.com/user/someone/playlist/37i9dQZF1DXcBWIGoYBM5M"),
            "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"
        )
    }

    func testOtherTextIsRefused() {
        XCTAssertNil(SpotifyURI.normalize(""))
        XCTAssertNil(SpotifyURI.normalize("https://example.com/playlist/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyURI.normalize("spotify:playlist"))
        XCTAssertNil(SpotifyURI.normalize("spotify:podcast:37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyURI.normalize("spotify:track:short"))
    }

    /// The URI goes inside an AppleScript string, so nothing that could close the string or
    /// add a command may pass.
    func testScriptInjectionIsRefused() {
        XCTAssertNil(SpotifyURI.normalize("spotify:track:4uLU6hMCjMI75M1A2tKUQC\" & do shell script \"x"))
        XCTAssertNil(SpotifyURI.normalize("spotify:track:4uLU6hMC\"jMI75M1A2tKUQC"))
        XCTAssertNil(SpotifyURI.normalize("spotify:track:4uLU6hMCjMI75M1A2tKUQC:extra"))
    }

    func testWebPathForATrack() {
        XCTAssertEqual(SpotifyURI.webPath(for: "spotify:track:4uLU6hMCjMI75M1A2tKUQC"), "track/4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertNil(SpotifyURI.webPath(for: "not a uri"))
    }

    // MARK: Fades

    func testFadeEndsExactlyOnTheTarget() {
        let steps = MusicFade.steps(from: 80, to: 0, seconds: 5)
        XCTAssertEqual(steps.last?.volume, 0)
        XCTAssertEqual(steps.last?.delay ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(steps.count, 50)
    }

    func testFadeOnlyGoesOneWay() {
        let down = MusicFade.steps(from: 70, to: 10, seconds: 3).map(\.volume)
        XCTAssertEqual(down, down.sorted(by: >))
        let up = MusicFade.steps(from: 0, to: 90, seconds: 2).map(\.volume)
        XCTAssertEqual(up, up.sorted())
    }

    /// A small change over a long time sends only the steps that change the volume.
    func testFadeDropsRepeatedVolumes() {
        let steps = MusicFade.steps(from: 50, to: 45, seconds: 10)
        XCTAssertEqual(steps.map(\.volume), [49, 48, 47, 46, 45])
        let delays = steps.map(\.delay)
        XCTAssertEqual(delays, delays.sorted())
    }

    func testZeroLengthFadeJumps() {
        let steps = MusicFade.steps(from: 60, to: 20, seconds: 0)
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps.first?.volume, 20)
        XCTAssertEqual(steps.first?.delay, 0)
    }

    func testFadeClampsVolumes() {
        let steps = MusicFade.steps(from: 140, to: -5, seconds: 1)
        XCTAssertEqual(steps.last?.volume, 0)
        XCTAssertLessThanOrEqual(steps.first?.volume ?? 0, 100)
    }

    func testClockText() {
        XCTAssertEqual(MusicFade.clock(0), "0:00")
        XCTAssertEqual(MusicFade.clock(65.9), "1:05")
        XCTAssertEqual(MusicFade.clock(3601), "60:01")
        XCTAssertEqual(MusicFade.secondsText(5), "5 s")
        XCTAssertEqual(MusicFade.secondsText(2.5), "2.5 s")
    }

    // MARK: Saved settings

    func testActionConfigRoundTrips() throws {
        let config = MusicActionConfig(kind: .fadeOut, item: "", volume: 40, seconds: 8, restoreVolume: false)
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(MusicActionConfig.self, from: data), config)
    }

    func testActionConfigToleratesMissingAndUnknownFields() throws {
        let json = #"{"kind":"somethingNew","volume":250,"seconds":-3}"#
        let config = try JSONDecoder().decode(MusicActionConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.kind, .toggle)
        XCTAssertEqual(config.app, .spotify)
        XCTAssertEqual(config.volume, 100)
        XCTAssertEqual(config.seconds, 0)
        XCTAssertTrue(config.restoreVolume)
    }

    func testModuleModelToleratesAnEmptyObject() throws {
        let model = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: Data("{}".utf8))
        XCTAssertEqual(model, MusicPlayerModuleModel())
        let clamped = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: Data(#"{"fadeOutSeconds":0}"#.utf8))
        XCTAssertEqual(clamped.fadeOutSeconds, 1)
    }

    func testModuleKindRoundTrips() throws {
        let kind = DashboardModuleKind.musicPlayer(MusicPlayerModuleModel(showsVolume: false, fadeOutSeconds: 12))
        let data = try JSONEncoder().encode(kind)
        XCTAssertEqual(try JSONDecoder().decode(DashboardModuleKind.self, from: data), kind)
    }

    func testTriggerConfigToleratesUnknownEvent() throws {
        let config = try JSONDecoder().decode(MusicPlayerTriggerConfig.self, from: Data(#"{"event":"later","cooldownSeconds":900}"#.utf8))
        XCTAssertEqual(config.event, .trackChanged)
        XCTAssertEqual(config.cooldownSeconds, 60)
    }

    func testGraphKeepsMusicConfigs() throws {
        var graph = DashboardGraph()
        let actionID = UUID().uuidString
        let triggerID = UUID().uuidString
        graph.musicActionConfigByNodeId[actionID] = MusicActionConfig(kind: .playItem, item: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        graph.musicTriggerConfigByNodeId[triggerID] = MusicPlayerTriggerConfig(event: .started)
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.musicActionConfigByNodeId, graph.musicActionConfigByNodeId)
        XCTAssertEqual(decoded.musicTriggerConfigByNodeId, graph.musicTriggerConfigByNodeId)
    }

    func testButtonActionRoundTrips() throws {
        let action = ButtonModuleAction.music(MusicActionConfig(kind: .setVolume, volume: 35))
        let data = try JSONEncoder().encode(action)
        XCTAssertEqual(try JSONDecoder().decode(ButtonModuleAction.self, from: data), action)
    }

    // MARK: Commands

    func testPlayItemNeedsAUsableLink() {
        XCTAssertEqual(MusicActionConfig(kind: .playItem, item: "").command, .failure(.noItem))
        XCTAssertEqual(MusicActionConfig(kind: .playItem, item: "https://example.com").command, .failure(.badItem))
        XCTAssertEqual(
            MusicActionConfig(kind: .playItem, item: "https://open.spotify.com/album/1DFixLWuPkv3KT3TnV35m3").command,
            .success(.playItem(uri: "spotify:album:1DFixLWuPkv3KT3TnV35m3"))
        )
    }

    func testFadeOutPausesAndRestores() {
        XCTAssertEqual(
            MusicActionConfig(kind: .fadeOut, seconds: 6, restoreVolume: true).command,
            .success(.fade(to: 0, seconds: 6, pauseAtEnd: true, restoreVolume: true))
        )
        XCTAssertEqual(
            MusicActionConfig(kind: .fadeTo, volume: 30, seconds: 2).command,
            .success(.fade(to: 30, seconds: 2, pauseAtEnd: false, restoreVolume: false))
        )
    }

    func testSummaries() {
        XCTAssertEqual(MusicActionConfig(kind: .next).summary, "Spotify: Next Track")
        XCTAssertEqual(MusicActionConfig(kind: .playItem, item: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M").summary, "Spotify: Play playlist")
        XCTAssertEqual(MusicActionConfig(kind: .fadeOut, seconds: 5).summary, "Spotify: Fade Out (5 s)")
    }

    // MARK: Events

    private func snapshot(_ playback: MusicPlaybackState, track: String?, availability: MusicPlayerSnapshot.Availability = .ready) -> MusicPlayerSnapshot {
        var s = MusicPlayerSnapshot()
        s.availability = availability
        s.playback = playback
        s.track = track.map { MusicTrack(id: $0, title: "Song \($0)", artist: "Band", album: "", duration: 200, artworkURL: nil) }
        s.readAt = Date()
        return s
    }

    func testTrackChangeAndStart() {
        let events = MusicPlayerEvent.transitions(from: snapshot(.paused, track: "spotify:track:a"), to: snapshot(.playing, track: "spotify:track:b"))
        XCTAssertEqual(events, [.trackChanged, .started])
    }

    func testPause() {
        XCTAssertEqual(MusicPlayerEvent.transitions(from: snapshot(.playing, track: "x"), to: snapshot(.paused, track: "x")), [.paused])
    }

    func testQuit() {
        let quit = snapshot(.stopped, track: nil, availability: .notRunning)
        XCTAssertEqual(MusicPlayerEvent.transitions(from: snapshot(.playing, track: "x"), to: quit), [.quit])
        XCTAssertEqual(MusicPlayerEvent.transitions(from: quit, to: quit), [])
    }

    /// The first read after Spotify opens, or after Relay is allowed in, isn't a change.
    func testFirstReadFiresNothing() {
        let before = snapshot(.stopped, track: nil, availability: .needsPermission)
        XCTAssertEqual(MusicPlayerEvent.transitions(from: before, to: snapshot(.playing, track: "x")), [])
        XCTAssertEqual(MusicPlayerEvent.transitions(from: MusicPlayerSnapshot(), to: snapshot(.playing, track: "x")), [])
    }

    func testPositionMovesOnlyWhilePlaying() {
        var s = snapshot(.playing, track: "x")
        s.position = 10
        s.readAt = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(s.position(at: Date(timeIntervalSince1970: 1005)), 15, accuracy: 0.001)
        XCTAssertEqual(s.position(at: Date(timeIntervalSince1970: 2000)), 200, accuracy: 0.001)
        s.playback = .paused
        XCTAssertEqual(s.position(at: Date(timeIntervalSince1970: 1005)), 10, accuracy: 0.001)
    }

    // MARK: Shared values

    func testSharedValuesForATrack() {
        var s = snapshot(.playing, track: "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
        s.volume = 64
        let values = Dictionary(uniqueKeysWithValues: SharedValueCatalog.musicObservations(app: .spotify, snapshot: s).map { ($0.key, $0) })
        XCTAssertEqual(values["music:spotify:playing"]?.payload, .boolean(true))
        XCTAssertEqual(values["music:spotify:volume"]?.payload, .number(64))
        XCTAssertEqual(values["music:spotify:now_playing"]?.payload, .text("Song spotify:track:4uLU6hMCjMI75M1A2tKUQC \u{2014} Band"))
        XCTAssertEqual(values["music:spotify:title"]?.name, "spotify_title")
    }

    func testSharedValuesWhenClosed() {
        let values = SharedValueCatalog.musicObservations(app: .spotify, snapshot: snapshot(.stopped, track: nil, availability: .notRunning))
        XCTAssertEqual(values.first { $0.key == "music:spotify:connected" }?.payload, .boolean(false))
        XCTAssertNil(values.first { $0.key == "music:spotify:title" })
        XCTAssertEqual(values.first { $0.key == "music:spotify:state" }?.status, .disconnected)
    }

    // MARK: AppleScript

    #if os(macOS)
    func testScriptLines() {
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .toggle), "playpause")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .setVolume(150)), "set sound volume to 100")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .setShuffle(true)), "set shuffling to true")
        XCTAssertEqual(
            MacMusicScriptingBridge.scriptBody(for: .playItem(uri: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")),
            "play track \"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M\""
        )
        XCTAssertNil(MacMusicScriptingBridge.scriptBody(for: .playItem(uri: "spotify:track:x\" & quit")))
        XCTAssertNil(MacMusicScriptingBridge.scriptBody(for: .fade(to: 0, seconds: 1, pauseAtEnd: true, restoreVolume: true)))
    }

    /// Spotify reports a track's duration in milliseconds, though its dictionary says seconds.
    func testDurationUnits() {
        XCTAssertEqual(MacMusicScriptingBridge.seconds(fromDuration: 215_000), 215, accuracy: 0.001)
        XCTAssertEqual(MacMusicScriptingBridge.seconds(fromDuration: 215), 215, accuracy: 0.001)
    }
    #endif

    // MARK: Apple Music

    func testAppleMusicPlaylistURIsAreCheckedAndUpperCased() {
        XCTAssertEqual(AppleMusicURI.normalize("applemusic:playlist:a1b2c3d4e5f60718"), "applemusic:playlist:A1B2C3D4E5F60718")
        XCTAssertEqual(AppleMusicURI.persistentID("applemusic:playlist:A1B2C3D4E5F60718"), "A1B2C3D4E5F60718")
        XCTAssertNil(AppleMusicURI.normalize("applemusic:playlist:A1B2\" & quit"))
        XCTAssertNil(AppleMusicURI.normalize("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(AppleMusicURI.normalize(""))
    }

    func testAppleMusicCommandsUseTheMusicDictionary() {
        let uri = "applemusic:playlist:A1B2C3D4E5F60718"
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .playItem(uri: uri), app: .appleMusic),
                       "play (first user playlist whose persistent ID is \"A1B2C3D4E5F60718\")")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .setShuffle(true), app: .appleMusic), "set shuffle enabled to true")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .setRepeat(true), app: .appleMusic), "set song repeat to all")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .setRepeat(false), app: .appleMusic), "set song repeat to off")
        XCTAssertEqual(MacMusicScriptingBridge.scriptBody(for: .toggle, app: .appleMusic), "playpause")
        // A Spotify link can't go to the Music app, nor an Apple Music playlist to Spotify.
        XCTAssertNil(MacMusicScriptingBridge.scriptBody(for: .playItem(uri: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), app: .appleMusic))
        XCTAssertNil(MacMusicScriptingBridge.scriptBody(for: .playItem(uri: uri), app: .spotify))
    }

    func testAppleMusicPlayActionNeedsAPlaylist() {
        var config = MusicActionConfig(app: .appleMusic, kind: .playItem)
        XCTAssertEqual(config.command, .failure(.noItem))
        config.item = "applemusic:playlist:a1b2c3d4e5f60718"
        XCTAssertEqual(config.command, .success(.playItem(uri: "applemusic:playlist:A1B2C3D4E5F60718")))
        XCTAssertEqual(config.summary, "Apple Music: Play playlist")
        config.item = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
        XCTAssertEqual(config.command, .failure(.badItem))
    }

    func testAppleMusicAnswerBecomesASnapshotWithItsPlaylist() throws {
        let list = NSAppleEventDescriptor.list()
        let items: [NSAppleEventDescriptor] = [
            .init(string: "ok"), .init(string: "playing"), .init(int32: 64), .init(double: 12.5),
            .init(boolean: true), .init(boolean: false), .init(string: "0123456789ABCDEF"),
            .init(string: "Song"), .init(string: "Band"), .init(string: "Album"), .init(double: 245),
            .init(string: ""), .init(string: "A1B2C3D4E5F60718"), .init(string: "Walk-in")
        ]
        for (i, item) in items.enumerated() { list.insert(item, at: i + 1) }
        let s = try XCTUnwrap(MacMusicScriptingBridge.snapshot(from: list, app: .appleMusic, previous: MusicPlayerSnapshot()))
        XCTAssertEqual(s.availability, .ready)
        XCTAssertEqual(s.playback, .playing)
        XCTAssertEqual(s.volume, 64)
        XCTAssertTrue(s.shuffling)
        XCTAssertEqual(s.track?.title, "Song")
        XCTAssertEqual(s.track?.duration ?? 0, 245, accuracy: 0.001)
        XCTAssertNil(s.track?.artworkURL)
        XCTAssertEqual(s.contextURI, "applemusic:playlist:A1B2C3D4E5F60718")
        XCTAssertEqual(s.contextName, "Walk-in")
        XCTAssertNil(MacMusicScriptingBridge.snapshot(from: .list(), app: .appleMusic, previous: s))
    }

    func testAppleMusicIsSavedAndHasItsOwnValues() throws {
        let tile = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: Data(#"{"app":"appleMusic"}"#.utf8))
        XCTAssertEqual(tile.app, .appleMusic)
        let action = try JSONDecoder().decode(MusicActionConfig.self, from: Data(#"{"app":"appleMusic","kind":"next"}"#.utf8))
        XCTAssertEqual(action.app, .appleMusic)
        var s = MusicPlayerSnapshot()
        s.availability = .ready
        s.track = MusicTrack(id: "0123456789ABCDEF", title: "Song", artist: "Band", album: "", duration: 1, artworkURL: nil)
        let values = SharedValueCatalog.musicObservations(app: .appleMusic, snapshot: s)
        XCTAssertEqual(values.first { $0.key == "music:appleMusic:title" }?.name, "apple_music_title")
    }

    func testPlayerMenusSplitThisMacFromAccounts() {
        XCTAssertEqual(Set(MusicPlayerApp.onThisMac + MusicPlayerApp.throughAccount), Set(MusicPlayerApp.allCases))
        XCTAssertTrue(MusicPlayerApp.onThisMac.allSatisfy(\.isOnThisMac))
        XCTAssertFalse(MusicPlayerApp.throughAccount.contains(where: \.isOnThisMac))
        XCTAssertTrue(MusicPlayerApp.appleMusic.pickerTitle.contains("this Mac"))
        XCTAssertTrue(MusicPlayerApp.spotifyAccount.pickerTitle.contains("another computer"))
    }

    func testOldSpotifySettingsLinkOpensTheMusicPage() {
        for value in ["spotify", "music"] {
            guard case .music = DashboardSettingsInitialSelection(notificationPageValue: value) else {
                return XCTFail("\(value) should open the Music page")
            }
        }
    }
}
