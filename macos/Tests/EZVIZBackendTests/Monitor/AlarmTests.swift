import XCTest
@testable import EZVIZBackend

/// Theo test_after_hours, test_alarm_ingest, test_catchup, test_detection_notifications_005, test_restart_dedupe.
final class AlarmTests: MonitorCase {
    func testEventAfterHoursIsNotifiedWithPhoto() async throws {
        clock.set("2026-12-15T22:29:00")
        let m = try await started()
        world.alarm("SERIALH3C", "2026-12-15T22:30:00+07:00")
        await run(m, 120)
        XCTAssertEqual(titled("🚨"), ["🚨 H3C · Che ống kính"])
        XCTAssertEqual(world.telegram.filter { $0.method == "sendPhoto" }.map(\.text), ["🚨 H3C · Che ống kính\n22:30:00 · 15/12/2026 (ngoài giờ)"])
        let r = try XCTUnwrap(latest("event").first)
        XCTAssertEqual([r["abnormal"], r["window"], r["source"], r["camera_online"], r["image_status"]],
                       [.bool(true), .string("after_hours"), .string("live"), .bool(true), .string("ok")])
        XCTAssertTrue(exists(r.text("image")!))
    }

    func testBurstSendsFirstThenOneGroupedMessage() async throws {
        let m = try await started(), base = clock.now()
        for i in 0..<4 { world.alarm("SERIALH3C", base + Double(5 + 12 * i)) }
        await run(m, 60)
        XCTAssertEqual(titled("🚨"), ["🚨 H3C · Che ống kính"])
        await run(m, 70)
        XCTAssertEqual(titled("🚨").count, 2)
        XCTAssertTrue(titled("🚨")[1].contains("thêm 3 sự kiện"))
        XCTAssertEqual(world.telegram.last?.text.split(separator: "\n").last, "Che ống kính ×3")
        XCTAssertEqual(world.telegram.last?.files, 3)
    }

    func testDetectionIsStoredWithoutNotification() async throws {
        let m = try await started()
        for type in [10002, 10013, 10014] { world.alarm("SERIALC6N", clock.now() + 10, type: type) }
        world.clearTelegram()
        await run(m, 180)
        XCTAssertEqual(latest("event").count, 3)
        XCTAssertEqual(titled("🚨"), [])
        XCTAssertTrue(world.telegram.isEmpty)
    }

    func testNetworkLossThenOneSummary() async throws {
        let m = try await started()
        world.networkDown = true
        for i in 0..<3 { world.alarm("SERIALH3C", clock.now() + Double(20 + 30 * i) * 60) }
        await run(m, 2 * 3600, step: 30)
        world.networkDown = false
        titles = []
        await run(m, 120, step: 30)
        XCTAssertEqual(latest("event").map { $0.text("source") }, ["catchup", "catchup", "catchup"])
        XCTAssertEqual(titled("🚨"), [])
        XCTAssertEqual(titled("📥").count, 1)
    }

    func testRateLimitAlertsOnceAndSlowsDown() async throws {
        let m = try await started(), path = "/api/lapp/alarm/device/list"
        world.nextCodes[path] = ["10029", "10029", "10029"]
        let before = world.asked(path)
        await run(m, 600, step: 30)
        XCTAssertEqual(titles.filter { $0.contains("giới hạn lượt gọi") }.count, 1)
        XCTAssertLessThan(world.asked(path) - before, 13)
        await run(m, 1200, step: 30)
        XCTAssertEqual(titles.filter { $0.contains("hoạt động lại") }.count, 1)
    }

    func testCatchUpAfterMacWasOff() async throws {
        _ = try await started()
        for t in ["2026-12-15T23:10:00", "2026-12-16T02:14:00", "2026-12-16T05:40:00"] { world.alarm("SERIALC6N", t + "+07:00") }
        clock.set("2026-12-16T07:45:00")
        titles = []
        world.clearTelegram()
        _ = try await started()
        let rows = latest("event")
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0["source"] == .string("catchup") && $0["camera_online"] == .null && exists($0.text("image")!) })
        XCTAssertEqual(titled("📥"), ["📥 Trong lúc Mac tắt (22:00 15/12 → 07:45 16/12):"])
        XCTAssertEqual(world.telegram.count, 1)
        XCTAssertTrue(world.telegram[0].text.contains("• C6N: 3 bất thường ngoài giờ (23:10, 02:14, 05:40)"))
    }

    func testCatchUpAfterSleepDoesNotRepeat() async throws {
        let m = try await started()
        await run(m, 120)
        titles = []
        for t in ["2026-12-15T23:10:00", "2026-12-16T02:14:00"] { world.alarm("SERIALC6N", t + "+07:00") }
        clock.set("2026-12-16T07:45:00")
        await m.scheduler.tick()
        XCTAssertEqual(latest("event").count, 2)
        await run(m, 180)
        XCTAssertEqual(titled("📥").count + titled("🚨").count, 1)
        XCTAssertEqual(latest("event").count, 2)
    }

    func testEventsOlderThanCloudKeepsAreReported() async throws {
        _ = try await started()
        clock.set("2026-12-26T08:00:00")
        world.clearTelegram()
        _ = try await started()
        XCTAssertTrue(world.telegram[0].text.contains("⚠️ C6N: không lấy lại được sự kiện 21:50 15/12 → 08:00 19/12 (cloud chỉ giữ 7 ngày)"))
    }

    func testCrashBetweenWriteAndSeenDoesNotDuplicate() async throws {
        let id = world.alarm("SERIALH3C", "2026-12-15T21:30:00+07:00")
        let first = try make()
        try await first.alarms.catchUp()
        try first.c.state.exec("DELETE FROM seen_alarm")  // như bị dừng ngay sau khi ghi dòng JSON
        try first.c.state.exec("DELETE FROM checkpoint")
        let second = try make()
        try await second.alarms.catchUp()
        XCTAssertEqual(lines().filter { $0["type"] == .string("event") }.count, 1)
        XCTAssertTrue(try second.c.state.isSeen(id))
    }

    func testImageStatusesAndRetry() async throws {
        let ok = world.alarm("SERIALH3C", "2026-12-15T21:00:00+07:00"), none = world.alarm("SERIALH3C", "2026-12-15T21:01:00+07:00", pic: false)
        let failed = world.alarm("SERIALH3C", "2026-12-15T21:02:00+07:00"), locked = world.alarm("SERIALH3C", "2026-12-15T21:03:00+07:00", encrypted: true)
        world.brokenPics = [failed]
        let m = try make()
        try await m.alarms.catchUp()
        func status(_ id: String) -> String? { m.c.events.latest("ezviz-" + id)?.text("image_status") }
        XCTAssertEqual([ok, none, failed, locked].map(status), ["ok", "missing", "failed", "encrypted"])
        world.brokenPics = []
        try await m.alarms.retryImages()
        XCTAssertEqual([ok, none, failed, locked].map(status), ["ok", "missing", "ok", "encrypted"])
        XCTAssertTrue(exists(m.c.events.latest("ezviz-" + failed)!.text("image")!))
    }

    func testAfterHoursNormalEventKeepsMetadataOnly() async throws {
        try edit("alarm_types = \"all\"", "alarm_types = [10014]")
        let id = world.alarm("SERIALH3C", "2026-12-15T21:30:00+07:00", type: 10002)
        let m = try make()
        try await m.alarms.catchUp()
        XCTAssertEqual([lines()[0]["abnormal"], lines()[0]["image"]], [.bool(false), .null])
        XCTAssertFalse(exists("snapshots/H3C"))
        XCTAssertTrue(try m.c.state.retryCandidates(sinceMS: 0).isEmpty)
        XCTAssertTrue(try m.c.state.isSeen(id))
    }
}
