import XCTest
@testable import EZVIZMonitorCore

final class OpeningHoursTests: XCTestCase {
    private let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!

    private func at(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func testContainsUsesHalfOpenRange() throws {
        let h = try XCTUnwrap(OpeningHours(start: "06:00", end: "13:30", timeZone: "Asia/Ho_Chi_Minh"))
        XCTAssertFalse(h.contains(at("2026-12-21 05:59")))
        XCTAssertTrue(h.contains(at("2026-12-21 06:00")))
        XCTAssertTrue(h.contains(at("2026-12-21 13:29")))
        XCTAssertFalse(h.contains(at("2026-12-21 13:30")))
    }

    func testPastClosingDecidesWhenClosedDayVideosAreDeleted() throws {
        let h = try XCTUnwrap(OpeningHours(start: "06:00", end: "13:30", timeZone: "Asia/Ho_Chi_Minh"))
        XCTAssertFalse(h.isPastClosing(at("2026-12-21 05:00")))
        XCTAssertFalse(h.isPastClosing(at("2026-12-21 13:29")))
        XCTAssertTrue(h.isPastClosing(at("2026-12-21 13:30")))
        XCTAssertEqual(h.closingText, "13:30")
    }

    func testUsesConfiguredTimeZoneNotMacTimeZone() throws {
        let h = try XCTUnwrap(OpeningHours(start: "06:00", end: "13:30", timeZone: nil))
        // 23:30 UTC ngày 20 = 06:30 ngày 21 giờ Việt Nam.
        let d = ISO8601DateFormatter().date(from: "2026-12-20T23:30:00Z")!
        XCTAssertTrue(h.contains(d))
    }

    func testOvernightHours() throws {
        let h = try XCTUnwrap(OpeningHours(start: "22:00", end: "02:00", timeZone: "Asia/Ho_Chi_Minh"))
        XCTAssertTrue(h.contains(at("2026-12-21 23:00")))
        XCTAssertTrue(h.contains(at("2026-12-22 01:00")))
        XCTAssertFalse(h.contains(at("2026-12-22 03:00")))
    }

    func testInvalidHoursAreRejected() {
        XCTAssertNil(OpeningHours(start: "6h", end: "13:30"))
        XCTAssertNil(OpeningHours(start: "06:00", end: "06:00"))
        XCTAssertNil(OpeningHours(start: "25:00", end: "13:30"))
    }

    func testStartsWheneverTheAppIsOpen() {
        let p = AutoStartPolicy()
        func should(active: Bool = false, ws: Bool = true, agent: Bool = false) -> Bool {
            p.shouldStart(now: Date(), isActive: active, hasWorkspace: ws, launchAgentRunning: agent)
        }
        XCTAssertTrue(should())
        XCTAssertFalse(should(active: true), "đang chạy thì thôi")
        XCTAssertFalse(should(ws: false), "chưa chọn thư mục dự án")
        XCTAssertFalse(should(agent: true), "LaunchAgent cũ đang chạy")
    }

    func testRetriesAfterFailureWithGrowingDelay() {
        var p = AutoStartPolicy()
        var now = at("2026-12-21 20:00")
        func should(_ d: Date) -> Bool {
            p.shouldStart(now: d, isActive: false, hasWorkspace: true, launchAgentRunning: false)
        }
        for delay in [60.0, 300, 900, 900] {
            p.started(at: now)
            p.failed(at: now)
            XCTAssertFalse(should(now.addingTimeInterval(delay - 1)))
            now = now.addingTimeInterval(delay)
            XCTAssertTrue(should(now))
        }
        // Chạy ổn 10 phút rồi mới lỗi: chờ lại từ 1 phút.
        p.started(at: now)
        now = now.addingTimeInterval(600)
        p.failed(at: now)
        XCTAssertEqual(p.failures, 1)
        XCTAssertTrue(should(now.addingTimeInterval(60)))
        p.failed(at: now)
        p.reset()
        XCTAssertTrue(should(now), "đổi cài đặt hoặc Mac thức dậy: thử ngay")
    }
}
