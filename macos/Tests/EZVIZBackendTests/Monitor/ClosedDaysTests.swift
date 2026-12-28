import XCTest
@testable import EZVIZBackend

/// Theo test_closed_days (010, 012). Phần tự tải video thuộc bước 3.
final class ClosedDaysTests: MonitorCase {
    private func close(_ m: Monitor, _ days: [String], _ closed: Bool = true) throws -> [String] { try m.closed.change(.strings(days), closed: .bool(closed)) }
    private func video(_ name: String, saved: String) throws -> String {
        let p = name.split(separator: "_"), d = p[1]
        return try touch("playback/\(p[0])/\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))/\(name)", saved: ShopTime.parse("\(Self.today)T\(saved)")!)
    }

    func testClosedDayHasNoAutomaticCaptureButManualWorks() async throws {
        clock.set("05:00:00")
        _ = try close(try make(), [Self.today])
        clock.set("10:00:00")
        let m = try await started()
        await run(m, 600)
        XCTAssertTrue(latest("scheduled").isEmpty)
        let state = try StatusBuilder(config: m.c.config, state: m.c.state, now: clock.now(), live: .init(startedAt: nil, nextCapture: m.snapshots.nextCapture,
                                                                                                         cleanupPrompt: .null, storageBytes: 0)).snapshot()
        XCTAssertEqual([state["mode"], state["closed_today"], state["closed_days"]], [.string("after_hours"), .bool(true), .strings([Self.today])])
        XCTAssertEqual(state["next_capture_at"], .string("2026-12-16T06:00:00+07:00"))
        let r = try await m.snapshots.capture(m.c.config.doorCamera!, source: "manual")
        XCTAssertEqual(r["window"], .string("after_hours"))
        _ = try close(m, [Self.tomorrow, "2026-12-17"])
        XCTAssertEqual(m.snapshots.nextCapture(m.c.config.doorCamera!).map(ShopTime.iso), "2026-12-18T06:00:00+07:00")
    }

    func testInvalidChangesChangeNothing() throws {
        clock.set("09:00:00")
        let m = try make()
        let bad: [(JSONValue, JSONValue)] = [
            (.strings(["2026-12-14"]), .bool(true)), (.strings(["2028-01-01"]), .bool(true)), (.strings(["15/12/2026"]), .bool(true)),
            (.strings([]), .bool(true)), (.string(Self.today), .bool(true)), (.strings([Self.today]), .string("yes")),
            (.array([.string(Self.today), .null]), .bool(true)),
        ]
        for (days, closed) in bad { XCTAssertThrowsError(try m.closed.change(days, closed: closed), "\(days)") }
        XCTAssertEqual(try m.c.state.closedDays(since: Self.today), [])
        XCTAssertEqual(try close(m, [Self.today, Self.today]), [Self.today])
        XCTAssertEqual(try close(m, [Self.today]), [])
    }

    func testVideosAndAutomaticPhotosAreDeletedAtClosingTime() async throws {
        clock.set("07:00:00")
        let m = try make(), cam = m.c.config.doorCamera!
        var changed: [String] = []
        let media = ClosedMedia(m.c, playback: PlaybackLink(changed: { changed.append("\($0) \($1)") }), cleared: { try m.daily.closedChanged([$0]) })
        func photo(_ time: String, _ source: String) async throws -> Record {
            clock.set(time)
            let r = try await m.snapshots.capture(cam, source: source)
            try FileManager.default.setAttributes([.modificationDate: clock.now()], ofItemAtPath: data + "/" + r.text("image")!)
            return r
        }
        let auto = try await photo("07:41:44", "live"), manual = try await photo("07:50:00", "manual")
        let old = try video("C6N_20261215_060000-060500.mp4", saved: "06:35:00")
        let kept = [try video("C6N_20261214_060000-060500.mp4", saved: "08:00:00"), try video("C6N_20261215_ghichu.mp4", saved: "08:00:00"),
                    try video("C6N_20261215_100000-100500.mp4", saved: "11:00:00")]
        clock.set("09:00:00")
        _ = try close(m, [Self.today])
        clock.set("11:59:59")
        try media.tick()
        XCTAssertTrue(exists(old) && exists(auto.text("image")!))
        clock.set("12:00:00")
        try media.tick()
        XCTAssertFalse(exists(old) || exists(auto.text("image")!))
        XCTAssertTrue(kept.allSatisfy(exists) && exists(manual.text("image")!))
        XCTAssertEqual(changed, ["C6N 2026-12-15"])
        let r = try XCTUnwrap(m.c.events.latest(auto.text("id")!))
        XCTAssertEqual([r["image"], r["image_status"]], [.null, .string("missing")])
        let late = try video("C6N_20261215_070000-070500.mp4", saved: "08:00:00")
        try media.tick()
        XCTAssertTrue(exists(late), "mỗi ngày nghỉ chỉ dọn một lần")
    }

    func testReopenedOrStillDownloadingKeepsVideos() throws {
        clock.set("09:00:00")
        let m = try make(), file = try video("C6N_20261215_060000-060500.mp4", saved: "06:35:00")
        _ = try close(m, [Self.today])
        clock.set("14:00:00")
        try ClosedMedia(m.c, playback: PlaybackLink(isDownloading: { _ in true }), cleared: { _ in }).tick()
        XCTAssertTrue(exists(file))
        _ = try close(m, [Self.today], false)
        try ClosedMedia(m.c, playback: PlaybackLink(), cleared: { _ in }).tick()
        XCTAssertTrue(exists(file))
    }

    func testReadmeListsClosedDays() throws {
        let m = try make()
        _ = try close(m, [Self.today])
        try m.writeReadme()
        let text = try String(contentsOfFile: data + "/README_for_ChatGPT.md", encoding: .utf8)
        XCTAssertTrue(text.contains("Ngày quán nghỉ: 2026-12-15."))
        XCTAssertTrue(text.contains("Ngày DD/MM/YYYY: quán đóng cửa, không thống kê khách."))
        XCTAssertFalse(text.contains("{open_start}") || text.contains("{closed_days}"))
    }
}
