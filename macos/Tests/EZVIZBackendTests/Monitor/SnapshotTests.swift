import XCTest
@testable import EZVIZBackend

/// Theo test_snapshots, test_snapshot_timing_005, test_opening_hours.
final class SnapshotTests: MonitorCase {
    private func shots(_ camera: String) -> [String] { latest("scheduled", camera).map { String($0.text("timestamp")!.dropFirst(11).prefix(8)) } }
    private func next(_ m: Monitor, _ camera: String) throws -> String? {
        try m.snapshots.nextCapture(m.c.config.camera(named: camera)).map(ShopTime.iso)
    }

    func testOneHourOfOpeningHours() async throws {
        clock.set("08:00:00")
        let m = try await started()
        await run(m, 3600)
        XCTAssertTrue((60...61).contains(shots("C6N").count), "\(shots("C6N").count)")
        XCTAssertEqual(shots("H3C").count, 5)
        for r in latest("scheduled") {
            XCTAssertEqual([r["image_status"], r["source"], r["window"]], [.string("ok"), .string("live"), .string("customer_count")])
            XCTAssertTrue(exists(r.text("image")!))
        }
    }

    func testStopsAtClosingTime() async throws {
        clock.set("11:58:00")
        let m = try await started()
        await run(m, 600)
        XCTAssertLessThan(try XCTUnwrap(shots("C6N").last), "12:00:00")
        XCTAssertEqual(try next(m, "C6N"), "2026-12-16T06:00:00+07:00")
    }

    func testOfflineCameraIsSkippedWithOneRecord() async throws {
        clock.set("08:00:00")
        world.online["SERIALH3C"] = false
        let m = try await started()
        await run(m, 1800)
        XCTAssertEqual(shots("H3C"), [])
        XCTAssertFalse(shots("C6N").isEmpty)
        XCTAssertEqual(latest("status", "H3C").filter { $0.text("status_kind") == "capture_skipped" }.count, 1)
        XCTAssertEqual(try m.c.state.camera(serial: "SERIALH3C").text("last_capture_error"), "camera đang offline, sẽ chụp lại khi camera online")
    }

    func testErrorsDoNotStopTheJob() async throws {
        clock.set("08:00:00")
        let m = try await started(), before = shots("C6N").count
        world.nextCodes["/api/lapp/device/capture"] = ["20008", "20007"]
        world.brokenPics = ["capture"]
        await run(m, 180)
        XCTAssertEqual(shots("C6N").count, before)
        XCTAssertNotNil(try m.c.state.camera(serial: "SERIALC6N").text("last_capture_error"))
        world.brokenPics = []
        await run(m, 120)
        XCTAssertGreaterThan(shots("C6N").count, before)
        XCTAssertEqual(try m.c.state.camera(serial: "SERIALC6N")["last_capture_error"], .null)
    }

    func testNoBurstAfterWake() async throws {
        clock.set("06:30:00")
        let m = try await started()
        await run(m, 120)
        let count = shots("C6N").count
        clock.set("09:30:00")
        await m.scheduler.tick()
        XCTAssertEqual(shots("C6N").count, count + 1)
    }

    func testCaptureNowMovesTheNextOneAndSurvivesRestart() async throws {
        try edit("serial = \"SERIALH3C\"", "serial = \"SERIALH3C\"\nsnapshot_seconds = 300")
        clock.set("09:00:00")
        let m = try make(), h3c = try m.c.config.camera(named: "H3C")
        try await m.snapshots.tick()
        world.nextCodes["/api/lapp/device/capture"] = ["20007"]
        clock.set("09:03:00")
        await assertThrows("EZVIZ không chụp được ảnh: [20007]") { try await m.snapshots.capture(h3c, source: "manual") }
        XCTAssertEqual(try next(m, "H3C"), "2026-12-15T09:05:00+07:00")
        clock.set("09:03:20")
        let r = try await m.snapshots.capture(h3c, source: "manual")
        XCTAssertEqual(r["source"], .string("manual"))
        XCTAssertEqual(try next(m, "H3C"), "2026-12-15T09:08:20+07:00")
        let again = try make()
        XCTAssertEqual(try next(again, "H3C"), "2026-12-15T09:08:20+07:00")
        clock.set("09:05:00")
        try await again.snapshots.tick()
        XCTAssertEqual(shots("H3C"), ["09:00:00", "09:03:20"])
    }

    func testRefusals() async throws {
        let m = try make(), cam = try m.c.config.camera(named: "C6N")
        try await m.snapshots.capture(cam, source: "manual")
        clock.advance(2)
        await assertThrows("chờ vài giây") { try await m.snapshots.capture(cam, source: "manual") }
        clock.advance(3)
        freeGB = 1
        await assertThrows("ổ đĩa chỉ còn 1.0 GB (< 5 GB)") { try await m.snapshots.capture(cam, source: "manual") }
        try edit("serial = \"SERIALH3C\"", "serial = \"SERIALH3C\"\nenabled = false")
        let off = try make()
        await assertThrows("đang tắt giám sát") { try await off.snapshots.capture(try off.c.config.camera(named: "H3C"), source: "manual") }
    }

    func testTakenNameGetsSuffixAndZeroTurnsOff() async throws {
        try edit("serial = \"SERIALH3C\"", "serial = \"SERIALH3C\"\nsnapshot_seconds = 0")
        try touch("snapshots/H3C/2026-12-15_22-00-00.jpg")
        let m = try make()
        let r = try await m.snapshots.capture(try m.c.config.camera(named: "H3C"), source: "manual")
        XCTAssertEqual(r.text("image"), "snapshots/H3C/2026-12-15_22-00-00_2.jpg")
        XCTAssertNil(try next(m, "H3C"))
    }
}
