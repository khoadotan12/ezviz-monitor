import XCTest
@testable import EZVIZBackend

/// Theo test_online_status, test_sd_health, test_outbox.
final class HealthTests: MonitorCase {
    private func kinds(_ camera: String) -> [String] { latest("status", camera).compactMap { $0.text("status_kind") } }

    func testOfflineThenOnline() async throws {
        let m = try await started()
        XCTAssertEqual(titled("📴") + titled("✅"), [])
        XCTAssertEqual(kinds("C6N"), ["online"])
        world.online["SERIALC6N"] = false
        await run(m, 600)
        XCTAssertEqual(kinds("C6N"), ["online", "offline"])
        XCTAssertEqual(latest("status", "C6N").last?["abnormal"], .bool(true))
        XCTAssertEqual(titled("📴"), ["📴 C6N offline (từ 22:00)"])
        world.online["SERIALC6N"] = true
        await run(m, 240)
        XCTAssertEqual(titled("✅ C6N online trở lại").count, 1)
        XCTAssertTrue(titled("✅")[0].contains("mất kết nối"))
    }

    func testCameraRemovedFromAccountIsNoLongerAsked() async throws {
        let m = try await started(), path = "/api/lapp/alarm/device/list"
        world.online["SERIALH3C"] = nil
        await run(m, 360)
        XCTAssertEqual(titles.filter { $0.contains("H3C không còn trong tài khoản") }.count, 1)
        XCTAssertEqual(kinds("H3C"), ["online", "removed_from_account"])
        let before = world.asked(path, "SERIALH3C")
        await run(m, 300)
        XCTAssertEqual(world.asked(path, "SERIALH3C"), before)
    }

    func testCardChangesAreReportedOnce() async throws {
        let m = try make()
        try await m.health.checkOnline()
        try await m.health.checkSD()
        XCTAssertEqual(kinds("C6N"), ["online"])
        world.disk = ["SERIALC6N": (0, ""), "SERIALH3C": (1, "2")]
        try await m.health.checkSD()
        try await m.health.checkSD()
        XCTAssertEqual(titled("💾"), ["💾 C6N: không có thẻ nhớ — camera không ghi hình vào thẻ",
                                      "💾 H3C: thẻ nhớ lỗi (chưa format) — camera có thể không ghi hình"])
        XCTAssertEqual(latest("status", "H3C").last?["abnormal"], .bool(true))
        world.disk["SERIALC6N"] = (1, "0")
        try await m.health.checkSD()
        XCTAssertEqual(kinds("C6N"), ["online", "no_sd", "sd_ok"])
        XCTAssertEqual(titles.last, "✅ C6N: thẻ nhớ bình thường trở lại")
        world.disk["SERIALC6N"] = (-1, "")  // camera không báo về thẻ
        try await m.health.checkSD()
        XCTAssertEqual(kinds("C6N").count, 3)
    }

    func testOfflineCameraCardIsNotChecked() async throws {
        world.online["SERIALH3C"] = false
        let m = try make()
        try await m.health.checkOnline()
        try await m.health.checkSD()
        XCTAssertEqual(world.asked("/api/lapp/device/status/get"), 1)
    }

    func testDiskAlertOncePerDay() async throws {
        freeGB = 1.5
        let m = try make()
        await m.health.checkDisk()
        await m.health.checkDisk()
        XCTAssertEqual(titled("💽"), ["💽 Ổ đĩa Mac chỉ còn 1.5 GB trống (< 5 GB)"])
        clock.advance(86400)
        await m.health.checkDisk()
        XCTAssertEqual(titled("💽").count, 2)
    }

    func testTelegramFailureIsQueuedAndRetried() async throws {
        let m = try make()
        world.telegramDown = true
        await m.c.dispatcher.send(Notice(title: "📴 C6N offline"))
        XCTAssertEqual(titles, ["📴 C6N offline"])
        clock.advance(31)
        try await m.c.dispatcher.flushOutbox()
        XCTAssertEqual(try m.c.state.outbox(status: "pending").map(\.attempts), [1])
        world.telegramDown = false
        clock.advance(120)
        try await m.c.dispatcher.flushOutbox()
        XCTAssertEqual(try m.c.state.pendingTelegram(), 0)
        XCTAssertEqual(world.telegram.map(\.text), ["📴 C6N offline"])
    }

    func testExpiredMessagesBecomeOne() async throws {
        let m = try make()
        world.telegramDown = true
        for i in 0..<5 {
            await m.c.dispatcher.send(Notice(title: "tin \(i)"))
            clock.advance(60)
        }
        clock.advance(25 * 3600)
        try await m.c.dispatcher.flushOutbox()
        world.telegramDown = false
        await m.c.dispatcher.send(Notice(title: "tin mới"))
        XCTAssertEqual(world.telegram.count, 2)
        XCTAssertTrue(world.telegram[1].text.contains("5 thông báo từ 22:00 đến 22:04 (15/12) chưa gửi được"))
        XCTAssertTrue(try m.c.state.outbox(status: "expired").isEmpty)
    }

    func testOldDetectionMessagesAreDropped() async throws {
        let m = try make()
        world.telegramDown = true
        for title in ["☀️ Tổng kết 14/12", "🚨 C6N · Phát hiện chuyển động", "📴 C6N offline"] { await m.c.dispatcher.send(Notice(title: title)) }
        try m.c.dispatcher.purgeLegacyDetection()
        XCTAssertEqual(try m.c.state.outbox(status: "pending").map { $0.payload["title"]?.string }, ["📴 C6N offline"])
    }
}
