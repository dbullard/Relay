import XCTest
@testable import Relay

/// Planning Center LIVE followed natively: reading the API, the plan outline, the countdown
/// maths, the shared poller, rate pacing, the tile's settings, triggers and shared values.
/// The JSON follows the documented Services API shapes (`Live`, `ItemTime`, `Person`).
@MainActor
final class PCOLiveSessionTests: XCTestCase {
    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    // MARK: - Reading LIVE

    private let runningJSON = """
    {"data":{"type":"Live","id":"77","attributes":{"title":"Sunday","can_control":true,"can_take_control":false,
        "live_channel":"abc","chat_room_channel":"def"},
      "relationships":{"current_item_time":{"data":{"type":"ItemTime","id":"501"}},
                       "next_item_time":{"data":{"type":"ItemTime","id":"502"}},
                       "controller":{"data":{"type":"Person","id":"p9"}}}},
     "included":[
       {"type":"ItemTime","id":"501",
        "attributes":{"live_start_at":"2026-12-13T15:05:12Z","live_end_at":null,"length":240,"exclude":false},
        "relationships":{"item":{"data":{"type":"Item","id":"song"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
       {"type":"ItemTime","id":"502","attributes":{"length":1800},
        "relationships":{"item":{"data":{"type":"Item","id":"message"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
       {"type":"Person","id":"p9","attributes":{"full_name":"Sam Keys","photo_thumbnail_url":"https://avatars.planningcenteronline.com/uploads/person/9/a.png"}}
     ]}
    """

    func testRunningLiveIsRead() throws {
        let envelope = try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(runningJSON.utf8))
        let state = PCOLiveState(envelope: envelope)
        XCTAssertTrue(state.isRunning)
        XCTAssertEqual(state.currentItemID, "song")
        XCTAssertEqual(state.currentStartedAt, date("2026-12-13T15:05:12Z"))
        XCTAssertEqual(state.planTimeID, "t1")
        XCTAssertEqual(state.currentItemTimeLength, 240)
        XCTAssertEqual(state.nextItemID, "message")
        XCTAssertEqual(state.controller?.name, "Sam Keys")
        XCTAssertEqual(state.controller?.personID, "p9")
        XCTAssertNotNil(state.controller?.photoURL)
        XCTAssertTrue(state.canControl)
        XCTAssertFalse(state.canTakeControl)
        // The rundown marker's view still reads the same.
        XCTAssertEqual(PCOLiveCurrentItem(envelope: envelope), PCOLiveCurrentItem(itemID: "song", startedAt: date("2026-12-13T15:05:12Z")))
    }

    func testLiveWithoutCurrentItemIsNotRunningEvenWithLeftovers() throws {
        // A stopped session can still name a next item and a controller: not running.
        let json = """
        {"data":{"type":"Live","id":"77","attributes":{},
          "relationships":{"current_item_time":{"data":null},
                           "next_item_time":{"data":{"type":"ItemTime","id":"502"}}}},
         "included":[{"type":"ItemTime","id":"502","attributes":{},
           "relationships":{"item":{"data":{"type":"Item","id":"message"}}}}]}
        """
        let state = PCOLiveState(envelope: try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(json.utf8)))
        XCTAssertFalse(state.isRunning)
        XCTAssertNil(state.nextItemID)
        XCTAssertNil(state.currentStartedAt)
    }

    func testEmptyLiveResponseIsNotRunning() throws {
        let state = PCOLiveState(envelope: try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data("{}".utf8)))
        XCTAssertEqual(state, .notRunning)
    }

    func testControllerNameFallsBackToFirstAndLast() throws {
        let json = """
        {"data":{"type":"Live","id":"1","relationships":{"controller":{"data":{"type":"Person","id":"p1"}}}},
         "included":[{"type":"Person","id":"p1","attributes":{"first_name":"Ada","last_name":"Lee"}}]}
        """
        let state = PCOLiveState(envelope: try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(json.utf8)))
        XCTAssertEqual(state.controller?.name, "Ada Lee")
    }

    func testLiveAsPlanningCenterSendsItAfterAService() throws {
        // Trimmed from a real response (2026-12-13, a past plan): nobody controls it, no
        // current item, and a next item time whose item is null.
        let json = """
        {"data":{"type":"Live","id":"92718373",
          "attributes":{"can_chat":true,"can_control":true,"can_control_video_feed":true,"can_take_control":true,
            "chat_room_channel":"organization_1_2","dates":"December 9, 2026","live_channel":"live_1_2_plan_3_4",
            "series_title":null,"title":null},
          "relationships":{"controller":{"data":null},"current_item_time":{"data":null},
            "next_item_time":{"data":{"id":"229707396","type":"ItemTime"}}}},
         "included":[{"type":"ItemTime","id":"229707396",
           "attributes":{"exclude":false,"length":4828,"length_offset":null,"live_end_at":null,"live_start_at":null},
           "relationships":{"item":{"data":null},"plan":{"data":{"id":"92718373","type":"Plan"}},
             "plan_time":{"data":{"id":"229707396","type":"PlanTime"}}}}],
         "meta":{"can_include":["controller","current_item_time","items","next_item_time","service_type"]}}
        """
        let state = PCOLiveState(envelope: try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(json.utf8)))
        XCTAssertFalse(state.isRunning)
        XCTAssertNil(state.controller)
        XCTAssertNil(state.nextItemID)
        XCTAssertTrue(state.canControl)
        XCTAssertTrue(state.canTakeControl)
    }

    func testItemsWithOddArrangementSequencesStillDecode() throws {
        // A plan's items failed to decode when one item's sequence held non-strings.
        let json = """
        {"title":"Song","item_type":"song","length":240,
         "custom_arrangement_sequence_full":[{"label":"Verse","number":1},{"name":"Chorus"},null,7,"Bridge"],
         "custom_arrangement_sequence_short":["V1","C"],
         "custom_arrangement_sequence":{"unexpected":true}}
        """
        let item = try JSONDecoder().decode(ItemAttr.self, from: Data(json.utf8))
        XCTAssertEqual(item.title, "Song")
        XCTAssertEqual(item.length, 240)
        XCTAssertEqual(item.custom_arrangement_sequence_full, ["Verse 1", "Chorus", "7", "Bridge"])
        XCTAssertEqual(item.custom_arrangement_sequence_short, ["V1", "C"])
        XCTAssertNil(item.custom_arrangement_sequence)
    }

    func testUnnamedServiceTimeShowsItsStartTime() throws {
        let start = date("2026-12-13T16:30:00Z")
        let unnamed = PCOLivePlanOutline.ServiceTime(id: "t", name: " ", startsAt: start, liveStartsAt: nil, itemIDs: [], plannedStarts: [:])
        XCTAssertEqual(PCOLiveClock.serviceTimeLabel(unnamed, timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US")),
                       "4:30\u{202F}PM")
        let named = PCOLivePlanOutline.ServiceTime(id: "t", name: "10:30 AM", startsAt: start, liveStartsAt: nil, itemIDs: [], plannedStarts: [:])
        XCTAssertEqual(PCOLiveClock.serviceTimeLabel(named), "10:30 AM")
    }

    // MARK: - Plan outline

    private let itemsJSON = """
    {"data":[
      {"type":"Item","id":"pre","attributes":{"title":"Countdown","item_type":"media","length":300,"service_position":"pre"}},
      {"type":"Item","id":"h1","attributes":{"title":"Worship","item_type":"header","length":0}},
      {"type":"Item","id":"welcome","attributes":{"title":"Welcome","item_type":"item","length":120,"description":"Host: Jo"}},
      {"type":"Item","id":"song","attributes":{"title":"Great Are You","item_type":"song","length":240}},
      {"type":"Item","id":"skip","attributes":{"title":"9:00 only","item_type":"item","length":60}},
      {"type":"Item","id":"message","attributes":{"title":"Message","item_type":"item","length":1800}},
      {"type":"Item","id":"post","attributes":{"title":"Walk-out","item_type":"media","length":180,"service_position":"post"}}
     ],
     "included":[
      {"type":"ItemTime","id":"a","attributes":{"exclude":false},"relationships":{"item":{"data":{"type":"Item","id":"pre"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
      {"type":"ItemTime","id":"b","attributes":{"exclude":false},"relationships":{"item":{"data":{"type":"Item","id":"welcome"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
      {"type":"ItemTime","id":"c","attributes":{"exclude":false},"relationships":{"item":{"data":{"type":"Item","id":"song"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
      {"type":"ItemTime","id":"d","attributes":{"exclude":true},"relationships":{"item":{"data":{"type":"Item","id":"skip"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
      {"type":"ItemTime","id":"e","attributes":{"exclude":false},"relationships":{"item":{"data":{"type":"Item","id":"message"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}},
      {"type":"ItemTime","id":"f","attributes":{"exclude":false},"relationships":{"item":{"data":{"type":"Item","id":"post"}},"plan_time":{"data":{"type":"PlanTime","id":"t1"}}}}
     ]}
    """
    private let timesJSON = """
    {"data":[
      {"type":"PlanTime","id":"t1","attributes":{"name":"10:30 AM","starts_at":"2026-12-13T16:30:00Z","time_type":"service"}},
      {"type":"PlanTime","id":"r1","attributes":{"name":"Rehearsal","starts_at":"2026-12-13T14:00:00Z","time_type":"rehearsal"}}
    ]}
    """

    private func outline() throws -> PCOLivePlanOutline {
        let items = try JSONDecoder().decode(PCOCollection<ItemAttr>.self, from: Data(itemsJSON.utf8))
        let times = try JSONDecoder().decode(PCOCollection<PlanTimeAttr>.self, from: Data(timesJSON.utf8))
        return PCOLivePlanOutline(itemsAndTimes: .init(items: items, planTimes: times), fetchedAt: date("2026-12-13T16:00:00Z"))
    }

    func testOutlineKeepsServiceTimesAndSkipsHeadersAndExcludedItems() throws {
        let outline = try outline()
        XCTAssertEqual(outline.serviceTimes.map(\.id), ["t1"], "rehearsals are left out")
        let time = try XCTUnwrap(outline.serviceTimes.first)
        XCTAssertEqual(time.name, "10:30 AM")
        XCTAssertEqual(time.itemIDs, ["pre", "welcome", "song", "message", "post"])
        XCTAssertEqual(time.plannedStarts["pre"], date("2026-12-13T16:25:00Z"))
        XCTAssertEqual(time.plannedStarts["welcome"], date("2026-12-13T16:30:00Z"))
        XCTAssertEqual(time.plannedStarts["song"], date("2026-12-13T16:32:00Z"))
        XCTAssertEqual(time.plannedStarts["message"], date("2026-12-13T16:36:00Z"))
        XCTAssertEqual(time.plannedStarts["post"], date("2026-12-13T17:06:00Z"))
        XCTAssertEqual(outline.item("welcome")?.detail, "Host: Jo")
        XCTAssertTrue(outline.item("h1")?.isHeader ?? false)
    }

    // MARK: - Countdown maths

    private func running(item: String, startedAt: String, next: String? = nil, planTime: String? = "t1") -> PCOLiveState {
        PCOLiveState(
            currentItemID: item, currentStartedAt: date(startedAt), planTimeID: planTime, currentItemTimeLength: nil,
            nextItemID: next, controller: nil, canControl: false, canTakeControl: false
        )
    }

    func testFullItemLengthCountsDownAndOverruns() throws {
        let outline = try outline()
        let state = running(item: "song", startedAt: "2026-12-13T16:33:00Z")
        let mid = PCOLiveClock.readout(state: state, outline: outline, mode: .fullItemLength, now: date("2026-12-13T16:34:30Z"))
        XCTAssertEqual(mid?.remainingSeconds, 150)
        XCTAssertEqual(mid?.itemElapsedSeconds, 90)
        XCTAssertEqual(mid?.current?.title, "Great Are You")
        XCTAssertEqual(mid?.next?.title, "Message", "next falls back to plan order")
        XCTAssertFalse(mid?.isOverrun ?? true)

        let over = PCOLiveClock.readout(state: state, outline: outline, mode: .fullItemLength, now: date("2026-12-13T16:37:12Z"))
        XCTAssertEqual(over?.remainingSeconds, -12)
        XCTAssertTrue(over?.isOverrun ?? false)
    }

    func testEndItemOnTimeUsesThePlannedEnd() throws {
        // Song planned 16:32–16:36 but started late at 16:33: one minute less than its length.
        let readout = PCOLiveClock.readout(
            state: running(item: "song", startedAt: "2026-12-13T16:33:00Z"), outline: try outline(),
            mode: .endItemOnTime, now: date("2026-12-13T16:34:00Z")
        )
        XCTAssertEqual(readout?.remainingSeconds, 120)
    }

    func testEndServiceOnTimeLeavesRoomForWhatsLeft() throws {
        // Planned end 17:06 (the post item doesn't count). At 16:40 with the 30 min message
        // still to come, the song must end by 16:36: 4 minutes over.
        let readout = PCOLiveClock.readout(
            state: running(item: "song", startedAt: "2026-12-13T16:33:00Z"), outline: try outline(),
            mode: .endServiceOnTime, now: date("2026-12-13T16:40:00Z")
        )
        XCTAssertEqual(readout?.remainingSeconds, -240)
        XCTAssertEqual(readout?.serviceRemainingSeconds, 26 * 60)
    }

    func testServiceClockAndDrift() throws {
        let readout = try XCTUnwrap(PCOLiveClock.readout(
            state: running(item: "song", startedAt: "2026-12-13T16:33:00Z"), outline: try outline(),
            mode: .fullItemLength, now: date("2026-12-13T16:34:00Z")
        ))
        XCTAssertEqual(readout.serviceTimeName, "10:30 AM")
        XCTAssertEqual(readout.serviceElapsedSeconds, 4 * 60, "from the planned start until LIVE reports one")
        // 3 min of song left + 30 min message: 17:07, a minute past the planned 17:06.
        XCTAssertEqual(readout.projectedEnd, date("2026-12-13T17:07:00Z"))
        XCTAssertEqual(readout.driftSeconds, 60)
    }

    func testNextFromLiveWinsOverPlanOrder() throws {
        let readout = PCOLiveClock.readout(
            state: running(item: "welcome", startedAt: "2026-12-13T16:30:00Z", next: "message"), outline: try outline(),
            mode: .fullItemLength, now: date("2026-12-13T16:31:00Z")
        )
        XCTAssertEqual(readout?.next?.id, "message")
    }

    func testUnknownItemStillShowsWithoutAnOutline() {
        let state = PCOLiveState(
            currentItemID: "x", currentStartedAt: date("2026-12-13T16:30:00Z"), planTimeID: nil, currentItemTimeLength: 60,
            nextItemID: nil, controller: nil, canControl: false, canTakeControl: false
        )
        let readout = PCOLiveClock.readout(state: state, outline: nil, mode: .endServiceOnTime, now: date("2026-12-13T16:30:20Z"))
        XCTAssertEqual(readout?.current?.title, "Item x")
        XCTAssertEqual(readout?.remainingSeconds, 40, "falls back to the item time's length")
        XCTAssertNil(readout?.driftSeconds)
    }

    func testItemWithNoLengthCountsUpOnly() throws {
        let state = PCOLiveState(
            currentItemID: "h1", currentStartedAt: date("2026-12-13T16:30:00Z"), planTimeID: "t1", currentItemTimeLength: nil,
            nextItemID: nil, controller: nil, canControl: false, canTakeControl: false
        )
        let readout = PCOLiveClock.readout(state: state, outline: try outline(), mode: .fullItemLength, now: date("2026-12-13T16:31:05Z"))
        XCTAssertNil(readout?.remainingSeconds)
        XCTAssertEqual(readout?.itemElapsedSeconds, 65)
    }

    func testNotRunningHasNoReadout() throws {
        XCTAssertNil(PCOLiveClock.readout(state: .notRunning, outline: try outline(), mode: .fullItemLength, now: Date()))
    }

    func testFormat() {
        XCTAssertEqual(PCOLiveClock.format(seconds: 245), "4:05")
        XCTAssertEqual(PCOLiveClock.format(seconds: 0), "0:00")
        XCTAssertEqual(PCOLiveClock.format(seconds: 3723), "1:02:03")
        XCTAssertEqual(PCOLiveClock.format(seconds: -12, signed: true), "+0:12")
        XCTAssertEqual(PCOLiveClock.format(seconds: -12), "-0:12")
    }

    // MARK: - Shared poller

    private func makeService(states: [PCOLiveState], outline: PCOLivePlanOutline?) -> (PCOLiveStatusService, () -> Int) {
        let service = PCOLiveStatusService()
        var queue = states
        var outlineFetches = 0
        service.fetchState = { _, _ in
            queue.count > 1 ? queue.removeFirst() : queue[0]
        }
        service.fetchOutline = { _, _ in
            outlineFetches += 1
            guard let outline else { throw URLError(.notConnectedToInternet) }
            return outline
        }
        return (service, { outlineFetches })
    }

    func testPollStoresStateAndPostsItemChangesAfterTheFirst() async throws {
        let outline = try outline()
        let (service, _) = makeService(states: [
            running(item: "welcome", startedAt: "2026-12-13T16:30:00Z"),
            running(item: "welcome", startedAt: "2026-12-13T16:30:00Z"),
            running(item: "song", startedAt: "2026-12-13T16:32:10Z")
        ], outline: outline)
        let key = PCOLiveStatusService.key(serviceTypeID: "st", planID: "plan")
        let token = service.subscribe(serviceTypeID: "st", planID: "plan", interval: 3600)
        defer { service.unsubscribe(token) }

        var titles: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: .pcoLiveItemChanged, object: nil, queue: nil) { note in
            titles.append(note.userInfo?[PCOLiveStatusService.UserInfoKey.title] as? String ?? "?")
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // The subscription's own first poll may already have run; drive the rest directly.
        _ = await service.pollOnce(key: key)
        _ = await service.pollOnce(key: key)
        _ = await service.pollOnce(key: key)
        XCTAssertEqual(service.state(for: key)?.currentItemID, "song")
        XCTAssertEqual(service.currentItem(serviceTypeID: "st", planID: "plan")?.itemID, "song")
        XCTAssertNotNil(service.outline(for: key))
        XCTAssertEqual(titles, ["Great Are You"], "the first sighting isn't a change; welcome→song is")
    }

    func testIntervalsFollowRunningAndSubscribers() async throws {
        let (service, _) = makeService(states: [running(item: "song", startedAt: "2026-12-13T16:33:00Z")], outline: try outline())
        let key = PCOLiveStatusService.key(serviceTypeID: "st", planID: "plan")
        let slow = service.subscribe(serviceTypeID: "st", planID: "plan", interval: 10)
        let fast = service.subscribe(serviceTypeID: "st", planID: "plan", interval: 3)
        XCTAssertEqual(service.requestedInterval(for: key), 3)
        let wait = await service.pollOnce(key: key)
        XCTAssertEqual(wait, 3, "running: the fastest subscriber's interval")
        service.unsubscribe(fast)
        XCTAssertEqual(service.requestedInterval(for: key), 10)
        XCTAssertNotNil(service.state(for: key), "still followed by the other subscriber")
        service.unsubscribe(slow)
        XCTAssertNil(service.state(for: key), "the last unsubscribe forgets the plan")

        let (idle, _) = makeService(states: [.notRunning], outline: nil)
        let token = idle.subscribe(serviceTypeID: "st", planID: "plan", interval: 2)
        defer { idle.unsubscribe(token) }
        let idleWait = await idle.pollOnce(key: key)
        XCTAssertEqual(idleWait, PCOLiveStatusService.idleInterval, "not running: check less often")
    }

    func testFailureKeepsLastStateButClearsTheRundownMarker() async throws {
        let service = PCOLiveStatusService()
        var fail = false
        service.fetchState = { _, _ in
            if fail { throw URLError(.notConnectedToInternet) }
            return PCOLiveState(
                currentItemID: "song", currentStartedAt: Date(), planTimeID: nil, currentItemTimeLength: nil,
                nextItemID: nil, controller: nil, canControl: false, canTakeControl: false
            )
        }
        service.fetchOutline = { _, _ in throw URLError(.notConnectedToInternet) }
        let key = PCOLiveStatusService.key(serviceTypeID: "st", planID: "plan")
        let token = service.subscribe(serviceTypeID: "st", planID: "plan", interval: 3600)
        defer { service.unsubscribe(token) }
        _ = await service.pollOnce(key: key)
        fail = true
        let wait = await service.pollOnce(key: key)
        XCTAssertEqual(wait, PCOLiveStatusService.failureInterval)
        XCTAssertEqual(service.state(for: key)?.currentItemID, "song", "the tile keeps the last state (dimmed as stale)")
        XCTAssertEqual(service.currentItems[key], .notRunning)
        XCTAssertNotNil(service.lastErrors[key])
    }

    func testOutlineIsFetchedAgainForAnUnknownItem() async throws {
        let outline = try outline()
        var now = date("2026-12-13T16:00:00Z")
        let (service, outlineFetches) = makeService(states: [
            running(item: "song", startedAt: "2026-12-13T16:33:00Z"),
            running(item: "brand-new", startedAt: "2026-12-13T16:37:00Z")
        ], outline: outline)
        service.now = { now }
        let key = PCOLiveStatusService.key(serviceTypeID: "st", planID: "plan")
        let token = service.subscribe(serviceTypeID: "st", planID: "plan", interval: 3600)
        defer { service.unsubscribe(token) }
        _ = await service.pollOnce(key: key)
        let afterFirst = outlineFetches()
        now = now.addingTimeInterval(5)
        _ = await service.pollOnce(key: key)
        XCTAssertEqual(outlineFetches(), afterFirst, "an unknown item waits out the minimum refetch gap")
        now = now.addingTimeInterval(PCOLiveStatusService.outlineMinRefetchInterval)
        _ = await service.pollOnce(key: key)
        XCTAssertEqual(outlineFetches(), afterFirst + 1)
    }

    // MARK: - Rate pacing

    func testRatePacingSlowsNearTheLimitOnly() {
        XCTAssertEqual(PCORateLimitPacing.interval(for: nil), PCORateLimitPacing.normalInterval)
        XCTAssertEqual(PCORateLimitPacing.interval(for: .init(limit: 100, count: 40, periodSeconds: 20)), PCORateLimitPacing.normalInterval)
        // 90 of 100 used: spread the 20 s window over the 10 left.
        XCTAssertEqual(PCORateLimitPacing.interval(for: .init(limit: 100, count: 90, periodSeconds: 20)), 2, accuracy: 0.001)
        XCTAssertEqual(PCORateLimitPacing.interval(for: .init(limit: 100, count: 130, periodSeconds: 20)), 20, accuracy: 0.001)
    }

    func testRateHeadersAreParsed() {
        XCTAssertEqual(PCORateLimitPacing.State(limit: "100", count: "118", period: "20 seconds"),
                       .init(limit: 100, count: 118, periodSeconds: 20))
        XCTAssertNil(PCORateLimitPacing.State(limit: nil, count: "3", period: nil))
        XCTAssertNil(PCORateLimitPacing.State(limit: "0", count: "3", period: nil))
        XCTAssertEqual(PCORateLimitPacing.State(limit: "75", count: "1", period: nil)?.periodSeconds, 20)
        // What Planning Center actually sends (2026-12-13): a bare number of seconds.
        XCTAssertEqual(PCORateLimitPacing.State(limit: "100", count: "4", period: "20"),
                       .init(limit: 100, count: 4, periodSeconds: 20))
    }

    func testRetryAfterIsHonoured() {
        XCTAssertEqual(PCORateLimitPacing.retryAfter("19"), 19)
        XCTAssertEqual(PCORateLimitPacing.retryAfter("0"), 1)
        XCTAssertEqual(PCORateLimitPacing.retryAfter(nil), PCORateLimitPacing.defaultRetryAfter)
        XCTAssertEqual(PCORateLimitPacing.retryAfter("soon"), PCORateLimitPacing.defaultRetryAfter)
        let now = date("2026-12-13T20:51:00Z")
        XCTAssertEqual(PCORateLimitPacing.retryAfter("Sun, 13 Dec 2026 20:51:30 GMT", now: now), 30, accuracy: 0.5)
    }

    // MARK: - Tile settings

    func testModuleModelDefaultsAndClamps() throws {
        let decoded = try JSONDecoder().decode(PCOLiveModuleModel.self, from: Data(#"{"countdownMode":"nope","updateIntervalSeconds":1,"warningSeconds":-5}"#.utf8))
        XCTAssertEqual(decoded.countdownMode, .fullItemLength)
        XCTAssertEqual(decoded.updateIntervalSeconds, 2)
        XCTAssertEqual(decoded.warningSeconds, 0)
        XCTAssertTrue(decoded.showsNext)
        XCTAssertEqual(PCOLiveModuleModel(), try JSONDecoder().decode(PCOLiveModuleModel.self, from: Data("{}".utf8)))
    }

    func testUrgency() {
        let model = PCOLiveModuleModel(warningSeconds: 30)
        XCTAssertEqual(model.urgency(remaining: 31), .normal)
        XCTAssertEqual(model.urgency(remaining: 30), .warning)
        XCTAssertEqual(model.urgency(remaining: 0), .warning)
        XCTAssertEqual(model.urgency(remaining: -1), .overrun)
        XCTAssertEqual(model.urgency(remaining: nil), .normal)
        XCTAssertEqual(PCOLiveModuleModel(warningSeconds: 0).urgency(remaining: 5), .normal)
    }

    func testModuleKindRoundTrips() throws {
        let kind = DashboardModuleKind.pcoLive(PCOLiveModuleModel(countdownMode: .endServiceOnTime, showsNext: false))
        let data = try JSONEncoder().encode(kind)
        XCTAssertEqual(try JSONDecoder().decode(DashboardModuleKind.self, from: data), kind)
        XCTAssertTrue(DashboardCanvasCullingPolicy.holdsLiveResource(kind), "keeps polling while scrolled off")
    }

    // MARK: - Triggers

    func testOldPlanningCenterTriggersKeepFiringOnPlanUpdates() throws {
        let old = try JSONDecoder().decode(DashboardGraph.PCOItemChangedTriggerConfig.self,
                                           from: Data(#"{"cooldownSeconds":2,"titleFilter":"Sermon"}"#.utf8))
        XCTAssertEqual(old.event, .planUpdated)
        XCTAssertEqual(old.titleFilter, "Sermon")
        var live = DashboardGraph.PCOItemChangedTriggerConfig(event: .liveItemOverran)
        live.titleFilter = "Message"
        let back = try JSONDecoder().decode(DashboardGraph.PCOItemChangedTriggerConfig.self, from: JSONEncoder().encode(live))
        XCTAssertEqual(back, live)
    }

    func testLiveTriggerTitleFilter() {
        XCTAssertTrue(GraphAutomationRuntime.pcoLiveTriggerMatches(filter: "", title: "Anything"))
        XCTAssertTrue(GraphAutomationRuntime.pcoLiveTriggerMatches(filter: " message ", title: "Message"))
        XCTAssertFalse(GraphAutomationRuntime.pcoLiveTriggerMatches(filter: "Message", title: "Message Q&A"))
    }

    func testLiveTriggersFollowEveryTabPlanOnlyWhenAGraphAsks() {
        var withPlan = DashboardTab(name: "Sunday", tiles: [])
        withPlan.serviceTypeID = "st"
        withPlan.planID = "plan"
        var noPlan = DashboardTab(name: "Lobby", tiles: [])
        noPlan.serviceTypeID = "st"

        var plain = DashboardGraph()
        plain.pcoItemChangedConfigByNodeId[UUID().uuidString] = .init(event: .planUpdated)
        XCTAssertEqual(GraphAutomationRuntime.pcoLivePlanKeys(tabs: [withPlan, noPlan], universalGraph: plain), [])

        var live = DashboardGraph()
        live.pcoItemChangedConfigByNodeId[UUID().uuidString] = .init(event: .liveItemChanged)
        XCTAssertEqual(GraphAutomationRuntime.pcoLivePlanKeys(tabs: [withPlan, noPlan], universalGraph: live), ["st|plan"])
        withPlan.graph = live
        XCTAssertEqual(GraphAutomationRuntime.pcoLivePlanKeys(tabs: [withPlan, noPlan], universalGraph: nil), ["st|plan"])
    }

    // MARK: - Shared values

    func testSharedValuesDescribeTheLiveItem() throws {
        let tabID = UUID()
        let source = PCOLiveSharedValueSource(
            tabID: tabID, tabName: "Sunday",
            state: PCOLiveState(
                currentItemID: "song", currentStartedAt: date("2026-12-13T16:33:00Z"), planTimeID: "t1",
                currentItemTimeLength: nil, nextItemID: nil,
                controller: .init(personID: "p9", name: "Sam Keys", photoURL: nil),
                canControl: false, canTakeControl: false
            ),
            outline: try outline(), isFresh: true, serverClockOffset: 0
        )
        let values = SharedValueCatalog.pcoLiveObservations(source, now: date("2026-12-13T16:37:10Z"))
        func value(_ field: String) -> SharedValuePayload? {
            values.first { $0.key == "planningcenter:\(tabID):live:\(field)" }?.payload
        }
        XCTAssertEqual(value("running"), .boolean(true))
        XCTAssertEqual(value("current_title"), .text("Great Are You"))
        XCTAssertEqual(value("next_title"), .text("Message"))
        XCTAssertEqual(value("controller"), .text("Sam Keys"))
        XCTAssertEqual(value("remaining_seconds"), .number(-10))
        XCTAssertEqual(value("remaining"), .text("+0:10"))
        XCTAssertEqual(value("overrun"), .boolean(true))
        XCTAssertTrue(values.allSatisfy { $0.status == .live })
        XCTAssertTrue(values.contains { $0.name == "planning_center_Sunday_live_current_title" })

        let stopped = PCOLiveSharedValueSource(tabID: tabID, tabName: "Sunday", state: .notRunning, outline: nil, isFresh: false, serverClockOffset: 0)
        let stoppedValues = SharedValueCatalog.pcoLiveObservations(stopped, now: Date())
        XCTAssertEqual(stoppedValues.map(\.payload), [.boolean(false)])
        XCTAssertEqual(stoppedValues.first?.status, .stale)
    }
}
