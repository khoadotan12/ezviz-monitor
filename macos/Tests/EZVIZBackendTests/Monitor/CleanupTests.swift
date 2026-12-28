import XCTest
@testable import EZVIZBackend

/// Theo test_daily_cleanup (005 §4, 007, 008).
final class CleanupTests: MonitorCase {
    private func snap(_ day: String, _ hour: String = "08") throws -> String { try touch("snapshots/C6N/\(day)_\(hour)-00-00.jpg") }
    private func video(_ day: String) throws -> String {
        try touch("playback/C6N/\(day)/C6N_\(day.replacingOccurrences(of: "-", with: ""))_060000-060500.mp4")
    }
    private func days(_ m: Monitor) -> [String] { m.cleanup.prompt?.payload["days"]?.array?.compactMap(\.string) ?? [] }

    func testNothingIsDeletedUntilConfirmed() async throws {
        clock.set("00:30:00")
        let m = try make(register: true)
        let old = [try snap("2026-12-11"), try video("2026-12-11")], keep = try snap("2026-12-12")
        try m.cleanup.check()
        let p = try XCTUnwrap(m.cleanup.prompt?.payload)
        XCTAssertEqual([p["days"], p["snapshots"], p["playback"], p["bytes"]], [.strings(["2026-12-11"]), .int(1), .int(1), .int(20)])
        await m.scheduler.tick()
        XCTAssertTrue(old.allSatisfy(exists))
        let late = try snap("2026-12-11", "09")  // xuất hiện sau khi hỏi
        XCTAssertEqual(try m.cleanup.answer(p["id"]!.string!, confirm: true), 2)
        XCTAssertFalse(old.contains(where: exists))
        XCTAssertTrue(exists(keep) && exists(late))
        XCTAssertFalse(exists("playback/C6N/2026-12-11"))
        try m.cleanup.check()
        XCTAssertNil(m.cleanup.prompt)
        clock.set("2026-12-16T00:30:00")
        try m.cleanup.check()
        XCTAssertEqual(days(m), ["2026-12-11", "2026-12-12"])
    }

    func testCancelAsksAgainNextDayWithEveryOlderDay() throws {
        clock.set("2026-12-24T00:30:00")
        let m = try make()
        let old = [try snap("2026-12-01"), try video("2026-12-19"), try video("2026-12-20")], next = try video("2026-12-21")
        try m.cleanup.check()
        XCTAssertEqual(days(m), ["2026-12-01", "2026-12-19", "2026-12-20"])
        XCTAssertEqual(try m.cleanup.answer(m.cleanup.prompt!.id, confirm: false), 0)
        let again = try make()
        clock.set("23:50:00")
        try again.cleanup.check()
        XCTAssertNil(again.cleanup.prompt)
        XCTAssertTrue(old.allSatisfy(exists))
        clock.set("2026-12-25T00:10:00")
        try again.cleanup.check()
        XCTAssertEqual(days(again), ["2026-12-01", "2026-12-19", "2026-12-20", "2026-12-21"])
        XCTAssertEqual(try again.cleanup.answer(again.cleanup.prompt!.id, confirm: true), 4)
        XCTAssertFalse(exists(next))
    }

    func testStaleAnswerDeletesNothing() throws {
        clock.set("00:30:00")
        let m = try make(), old = try snap("2026-12-11")
        try m.cleanup.check()
        let stale = m.cleanup.prompt!.id
        _ = try snap("2026-12-12")
        clock.set("2026-12-16T00:10:00")
        try m.cleanup.check()
        XCTAssertThrowsError(try m.cleanup.answer(stale, confirm: true))
        XCTAssertTrue(exists(old) && m.cleanup.prompt != nil)
    }

    func testOldLinesAndClipsWaitForTheSameAnswer() throws {
        clock.set("00:30:00")
        let m = try make(), clip = try touch("clips/C6N/2026-10-01_08-00-00.mp4"), cam = m.c.config.doorCamera!
        for day in ["2026-10-01", "2026-12-14"] {
            try m.c.events.append(.make(type: "status", camera: cam, when: ShopTime.at(day, minutes: 480), window: "after_hours", abnormal: false,
                                        source: "live", online: true, ["status_kind": .string("online")]))
        }
        try m.cleanup.check()
        let p = try XCTUnwrap(m.cleanup.prompt?.payload)
        XCTAssertEqual([p["days"], p["old_lines"], p["old_files"]], [.strings([]), .int(1), .int(1)])
        XCTAssertTrue(exists(clip))
        _ = try m.cleanup.answer(p["id"]!.string!, confirm: true)
        XCTAssertFalse(exists(clip))
        XCTAssertEqual(lines().map { $0.text("date") }, ["2026-12-14"])
    }

    func testUnknownBusyAndRecentFilesAreLeftAlone() throws {
        clock.set("00:30:00")
        let busy = "playback/C6N/2026-12-10"
        let m = try make(playback: PlaybackLink(busyFolder: { $0 == busy }))
        let keep = [try video("2026-12-10"), try touch("snapshots/C6N/ghi-chu.jpg"), try touch("snapshots/C6N/2026-12-11_08-00-00.jpg", saved: Date())]
        try FileManager.default.createSymbolicLink(atPath: data + "/snapshots/C6N/2026-12-11_09-00-00.jpg", withDestinationPath: project.path + "/.env")
        try m.cleanup.check()
        XCTAssertNil(m.cleanup.prompt)
        XCTAssertTrue(keep.allSatisfy(exists))
        XCTAssertEqual(try m.c.state.lastMediaCleanup(), "2026-12-15")
    }
}
