import XCTest
@testable import EZVIZMonitorCore

final class CleanupPromptTests: XCTestCase {
    override func tearDown() { LanguageStore.shared.current = .vi }

    private func prompt(days: [String], lines: Int = 0) -> CleanupPrompt {
        CleanupPrompt(id: "a|b", days: days, snapshots: 1, playback: 117, bytes: 2_500_000_000, oldBefore: "2026-11-24",
                      oldLines: lines, oldFiles: 0)
    }

    func testMessageNamesEveryDayAndSaysCancelIsSafe() {
        let vi = prompt(days: ["2026-12-19", "2026-12-20"]).message
        XCTAssertTrue(vi.contains("19/12, 20/12: 1 ảnh, 117 video"), vi)
        XCTAssertTrue(vi.contains("ngày mai hỏi lại"))
        XCTAssertFalse(vi.contains("Nhật ký sự kiện"))
        LanguageStore.shared.current = .en
        let en = prompt(days: [], lines: 1).message
        XCTAssertTrue(en.contains("before 24/11: 1 line, 0 files"), en)
        XCTAssertFalse(en.contains("Photos and videos"))
    }

    func testManyDaysAreShortened() {
        let days = (10...16).map { "2026-12-\($0)" }
        XCTAssertEqual(DayText.list(Array(days.prefix(5))), "10/12, 11/12, 12/12, 13/12, 14/12")
        XCTAssertEqual(DayText.list(days), "10/12 – 16/12 (7 ngày)")
        LanguageStore.shared.current = .en
        XCTAssertEqual(DayText.list(days), "10/12 – 16/12 (7 days)")
    }

    func testAnswerCommandCarriesTheShownPrompt() throws {
        let line = BackendCommand.cleanup(prompt: "a|b", confirm: false, id: "9").line()
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(obj["cmd"] as? String, "cleanup")
        XCTAssertEqual(obj["prompt"] as? String, "a|b")
        XCTAssertEqual(obj["confirm"] as? Bool, false)
    }

    func testDecodesPromptFromBackend() throws {
        let json = #"{"id":"x","days":["2026-12-20"],"snapshots":0,"playback":117,"bytes":5,"old_before":"2026-11-24","old_lines":0,"old_files":0}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        XCTAssertEqual(try decoder.decode(CleanupPrompt.self, from: Data(json.utf8)).days, ["2026-12-20"])
    }
}
