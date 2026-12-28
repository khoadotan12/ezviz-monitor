import XCTest
@testable import EZVIZBackend

/// Theo test_daily_job (001 US7, 005 §5, 012).
final class DailyJobTests: MonitorCase {
    private var coverages: [Record] { lines().filter { $0["type"] == .string("coverage") } }
    private func add(_ m: Monitor, _ type: String, _ time: String, _ extra: Record) throws {
        try m.c.events.append(.make(type: type, camera: m.c.config.doorCamera!, when: ShopTime.parse(time)!, window: "customer_count", abnormal: false,
                                    source: "live", online: true, extra))
    }
    private func person(_ m: Monitor, _ time: String) throws {
        try add(m, "event", time, ["event_type": .int(10002), "event_name": .string("Người"), "image": .null, "image_status": .string("missing")])
    }
    private func job(_ m: Monitor, _ day: String = today) throws -> Record { try XCTUnwrap(try m.c.state.dayJob(day, camera: "C6N")) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        clock.set("05:00:00")
    }

    func testRunsOnceAfterClosingAndRecordsFallback() async throws {
        let m = try make()
        try person(m, "2026-12-15T08:00:00")
        clock.set("12:14:00")
        try await m.daily.tick()
        XCTAssertTrue(coverages.isEmpty)
        clock.set("12:15:00")
        try await m.daily.tick()
        clock.set("13:00:00")
        try await m.daily.tick()
        XCTAssertEqual(coverages.count, 1)
        XCTAssertEqual([coverages[0]["clip_fallback_reason"], coverages[0]["person_events_count"]], [.string("clips_disabled"), .int(1)])
        XCTAssertEqual([try job(m)["clips_status"], try job(m)["clips_total"]], [.string("fallback"), .int(1)])
        XCTAssertNotNil(try job(m).text("summary_sent_at"))
        XCTAssertTrue(world.telegram.isEmpty)
    }

    func testGapsForMacOffAndCameraOffline() async throws {
        let m = try make()
        for minute in 0..<360 where minute < 30 || minute >= 60 && minute < 180 || minute >= 210 {
            try add(m, "scheduled", ShopTime.iso(ShopTime.at(Self.today, minutes: 360 + minute)), ["image": .string("x"), "image_status": .string("ok")])
        }
        try add(m, "status", "2026-12-15T09:00:00", ["status_kind": .string("offline")])
        try add(m, "status", "2026-12-15T09:30:00", ["status_kind": .string("online")])
        clock.set("12:20:00")
        try await m.daily.tick()
        let gaps = coverages[0]["gaps"]!.array!.map { [$0["from"]!.string!, $0["to"]!.string!, $0["reason"]!.string!] }
        XCTAssertEqual(gaps, [["2026-12-15T06:29:00+07:00", "2026-12-15T07:00:00+07:00", "mac_off_no_snapshots"],
                              ["2026-12-15T09:00:00+07:00", "2026-12-15T09:30:00+07:00", "camera_offline"]])
        XCTAssertEqual(coverages[0]["scheduled_count"], .int(300))
    }

    func testMissedDaysAreCaughtUpButNotBeforeFirstRun() async throws {
        let m = try make()
        clock.set("2026-12-17T13:00:00")
        for _ in 0..<4 { try await m.daily.tick() }
        XCTAssertEqual(coverages.compactMap { $0.text("date") }, ["2026-12-15", "2026-12-16", "2026-12-17"])
    }

    func testInterruptedDayCountsAsFailedAttempt() async throws {
        let first = try make()
        try first.c.state.updateDayJob(Self.today, camera: "C6N", ["clips_status": .string("running")])
        clock.set("12:40:00")
        let m = try make(register: true)
        XCTAssertEqual([try job(m)["clips_status"], try job(m)["attempts"]], [.string("partial"), .int(1)])
        try await m.daily.tick()
        XCTAssertEqual(try job(m)["attempts"], .int(2))
    }

    func testClosedDayLineIsRewrittenAfterReopening() async throws {
        let m = try make()
        _ = try m.closed.change(.strings([Self.today]), closed: .bool(true))
        clock.set("12:30:00")
        try await m.daily.tick()
        XCTAssertEqual(coverages.last?.text("note"), "Ngày 15/12/2026 quán đóng cửa, không thống kê khách.")
        XCTAssertEqual([coverages.last?["store_closed"], coverages.last?["gaps"]], [.bool(true), .array([])])
        try m.daily.closedChanged(try m.closed.change(.strings([Self.today]), closed: .bool(false)))
        try await m.daily.tick()
        XCTAssertEqual(coverages.count, 2)
        XCTAssertEqual(coverages[0]["id"], coverages[1]["id"])
        XCTAssertNil(coverages[1]["store_closed"])
        XCTAssertEqual(coverages[1]["gaps"]?.array?.count, 1)
    }

    func testClipWindowsMergeAndSkipSavedClips() throws {
        let m = try make(), clip = m.c.config.clips
        try person(m, "2026-12-15T08:00:00")
        try person(m, "2026-12-15T08:00:05")
        try person(m, "2026-12-15T10:00:00")
        let windows = m.daily.clipWindows(Self.today, m.c.config.doorCamera!)
        XCTAssertEqual(windows.first?.start, ShopTime.parse("2026-12-15T08:00:00")! - Double(clip.preSeconds))
        XCTAssertEqual(windows.last?.end, ShopTime.parse("2026-12-15T10:00:00")! + Double(clip.postSeconds))
        try add(m, "video_clip", "2026-12-15T10:00:00", ["clip_status": .string("ok"), "clip_start": .string("2026-12-15T09:00:00+07:00"),
                                                         "clip_end": .string("2026-12-15T11:00:00+07:00")])
        XCTAssertEqual(m.daily.clipWindows(Self.today, m.c.config.doorCamera!).count, windows.count - 1)
    }
}
