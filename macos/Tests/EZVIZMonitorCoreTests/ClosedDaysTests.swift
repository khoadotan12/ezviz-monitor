import XCTest
@testable import EZVIZMonitorCore

final class ClosedDaysTests: XCTestCase {
    func testConsecutiveDaysBecomeOneRangeAcrossNewYear() {
        let ranges = ClosedRange.group(["2027-01-01", "2026-12-26", "2026-12-31", "2027-01-02", "sai"])
        XCTAssertEqual(ranges.map(\.text), ["26/12", "31/12 – 02/01"])
        XCTAssertEqual(ranges[1].days, ["2026-12-31", "2027-01-01", "2027-01-02"])
        XCTAssertEqual(ClosedRange.group([]), [])
    }

    func testPickedRangeIncludesBothEndsInAnyOrder() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let a = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23))!
        let b = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 1))!
        let expected = ["2026-12-30", "2026-12-31", "2027-01-01"]
        XCTAssertEqual(ClosedRange.days(from: a, to: b, calendar: cal), expected)
        XCTAssertEqual(ClosedRange.days(from: b, to: a, calendar: cal), expected)
        XCTAssertEqual(ClosedRange.days(from: a, to: a, calendar: cal), ["2026-12-30"])
    }

    func testCommandLine() throws {
        let line = BackendCommand.closedDays(days: ["2026-12-26"], closed: true, id: "7").line()
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(obj["cmd"] as? String, "closed_days")
        XCTAssertEqual(obj["days"] as? [String], ["2026-12-26"])
        XCTAssertEqual(obj["closed"] as? Bool, true)
    }
}
