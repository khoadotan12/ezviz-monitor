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

    func testUsesConfiguredTimeZoneNotMacTimeZone() throws {
        let h = try XCTUnwrap(OpeningHours(start: "06:00", end: "13:30", timeZone: nil))
        // 23:30 UTC ngày 20 = 06:30 ngày 21 giờ Việt Nam.
        let d = ISO8601DateFormatter().date(from: "2026-12-20T23:30:00Z")!
        XCTAssertTrue(h.contains(d))
        XCTAssertEqual(h.sessionKey(d), "2026-12-21")
    }

    func testOvernightHours() throws {
        let h = try XCTUnwrap(OpeningHours(start: "22:00", end: "02:00", timeZone: "Asia/Ho_Chi_Minh"))
        XCTAssertTrue(h.contains(at("2026-12-21 23:00")))
        XCTAssertTrue(h.contains(at("2026-12-22 01:00")))
        XCTAssertFalse(h.contains(at("2026-12-22 03:00")))
        XCTAssertEqual(h.sessionKey(at("2026-12-22 01:00")), "2026-12-21")
    }

    func testInvalidHoursAreRejected() {
        XCTAssertNil(OpeningHours(start: "6h", end: "13:30"))
        XCTAssertNil(OpeningHours(start: "06:00", end: "06:00"))
        XCTAssertNil(OpeningHours(start: "25:00", end: "13:30"))
    }

    func testAutoStartOnlyInHoursAndOncePerSession() throws {
        let h = try XCTUnwrap(OpeningHours(start: "06:00", end: "13:30", timeZone: "Asia/Ho_Chi_Minh"))
        func should(_ t: String, active: Bool = false, ws: Bool = true, agent: Bool = false, last: String? = nil) -> Bool {
            AutoStartPolicy.shouldStart(now: at(t), hours: h, isActive: active, hasWorkspace: ws,
                                        launchAgentRunning: agent, lastSession: last)
        }
        XCTAssertTrue(should("2026-12-21 08:00"))
        XCTAssertFalse(should("2026-12-21 05:30"), "ngoài giờ không tự bắt đầu")
        XCTAssertFalse(should("2026-12-21 14:00"), "sau giờ đóng cửa không tự bắt đầu")
        XCTAssertFalse(should("2026-12-21 08:00", active: true), "đang chạy thì thôi")
        XCTAssertFalse(should("2026-12-21 08:00", ws: false), "chưa chọn thư mục dự án")
        XCTAssertFalse(should("2026-12-21 08:00", agent: true), "LaunchAgent cũ đang chạy")
        XCTAssertFalse(should("2026-12-21 09:00", last: "2026-12-21"), "đợt này đã tự bắt đầu (vd backend lỗi)")
        XCTAssertTrue(should("2026-12-22 06:00", last: "2026-12-21"), "sáng hôm sau tự bắt đầu lại")
        XCTAssertFalse(AutoStartPolicy.shouldStart(now: at("2026-12-21 08:00"), hours: nil, isActive: false,
                                                  hasWorkspace: true, launchAgentRunning: false, lastSession: nil))
    }
}
