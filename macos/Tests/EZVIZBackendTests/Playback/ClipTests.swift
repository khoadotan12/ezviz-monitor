import XCTest
@testable import EZVIZBackend

/// Theo tests/unit/test_clip_windows.py và tests/integration/test_clips.py (001 US7).
final class ClipTests: MonitorCase {
    private let open = ShopTime.make("2026-12-15T06:00:00")!, close = ShopTime.make("2026-12-15T12:00:00")!
    private func t(_ clock: String) -> Date { ShopTime.make("2026-12-15T" + clock)! }
    private func windows(_ times: [Date], covered: [ClipPlan.Span] = []) -> [ClipWindow] {
        ClipPlan.windows(times.enumerated().map { ($1, "A\($0)") }, open: open, close: close, ClipSettings(), covered: covered)
    }
    private func check(_ times: [Date], _ result: [ClipWindow], covered: [ClipPlan.Span] = [], line: UInt = #line) {
        XCTAssertTrue(result.allSatisfy { $0.seconds <= 60 }, line: line)
        let spans = result.map { ($0.start, $0.end) } + covered.map { ($0.start, $0.end) }
        for t in times where t >= open && t < close { XCTAssertTrue(spans.contains { $0.0 <= t && t <= $0.1 }, line: line) }
        let ordered = result.sorted { $0.start < $1.start }
        XCTAssertTrue(zip(ordered, ordered.dropFirst()).allSatisfy { $0.end <= $1.start }, line: line)
    }

    func testWindowsMergeSplitAndStayInOpeningHours() {
        XCTAssertEqual(windows([t("08:00:00")]), [ClipWindow(start: t("07:59:55"), end: t("08:00:10"), alarmIDs: ["A0"])])
        XCTAssertEqual(windows([t("08:00:00"), t("08:00:24")]).count, 1)
        XCTAssertEqual(windows([t("08:00:00"), t("08:00:26")]).count, 2)
        let long = (0..<20).map { t("08:00:00") + Double(10 * $0) }, split = windows(long)
        XCTAssertEqual([split.count, Set(split.flatMap(\.alarmIDs)).count], [4, 20])
        XCTAssertEqual(split.last?.end, t("08:03:20"))
        check(long, split)
        XCTAssertEqual(windows([t("05:59:50"), t("06:00:01"), t("11:59:59"), t("12:00:05")]).flatMap(\.alarmIDs), ["A1", "A2"])
    }

    func testRerunOnlyCutsUncoveredParts() {
        let covered = windows([t("08:00:00")]).map { (start: $0.start, end: $0.end) }, times = [t("08:00:00"), t("08:00:20")]
        let result = windows(times, covered: covered)
        XCTAssertEqual(result.map(\.start), [t("08:00:10")])
        XCTAssertEqual(result.map(\.end), [t("08:00:30")])
        check(times, result, covered: covered)
        XCTAssertTrue(windows(times, covered: covered + result.map { ($0.start, $0.end) }).isEmpty)
    }

    func testRandomDetectionsKeepTheRules() {
        for _ in 0..<50 {
            let times = (0..<Int.random(in: 1...80)).map { _ in open + Double(Int.random(in: -60...21_660)) }.sorted()
            check(times, windows(times))
        }
    }

    // MARK: cắt clip trong ngày

    private final class FakeCamera: @unchecked Sendable {
        private let lock = NSLock()
        var broken = false, hang = false
        func record(_ dest: String, _ window: ClipWindow) async throws -> Double {
            if hang { try await Task.sleep(for: .seconds(60)) }
            if lock.withLock({ broken }) { throw ClipError(description: "không ghi được video phát lại: thử", unavailable: true) }
            try Data("clip".utf8).write(to: URL(fileURLWithPath: dest))
            return window.seconds
        }
    }
    private func ready(_ camera: FakeCamera, available: Bool = true) throws -> Monitor {
        try edit("[clips]\nenabled = false", "[clips]\nenabled = true")
        clips = ClipSource(available: { available }) { { _, window, dest in try await camera.record(dest, window) } }
        clock.set("05:00:00")
        let m = try make()
        clock.set("12:20:00")
        return m
    }
    private func person(_ m: Monitor, _ at: Date, _ id: String) throws {
        try m.c.events.append(.make(id: "ezviz-" + id, type: "event", camera: m.c.config.doorCamera!, when: at, window: Modes.open, abnormal: false,
                                    source: "live", online: true, ["event_type": .int(10002), "event_name": .string("Người"), "image": .null, "image_status": .string("missing")]))
    }
    private func finish(_ m: Monitor) async throws {
        try m.daily.tick()
        await m.daily.waitForClips()
        try m.daily.tick()
    }
    private func job(_ m: Monitor) throws -> Record { try XCTUnwrap(try m.c.state.dayJob(Self.today, camera: "C6N")) }

    func testFortyDetectionsMakeEightClipsAndCoverage() async throws {
        let m = try ready(FakeCamera())
        for g in 0..<8 { for k in 0..<5 { try person(m, t("08:00:00") + Double(600 * g + 4 * k), String(format: "AL%03d", 5 * g + k)) } }
        try await finish(m)
        let made = latest("video_clip").sorted { $0.text("id")! < $1.text("id")! }  // cắt song song nên thứ tự ghi không cố định
        XCTAssertEqual([made.count, Set(made.flatMap { $0["alarm_ids"]!.array!.map { $0.string! } }).count], [8, 40])
        XCTAssertEqual(made[0].text("id"), "clip-C6N-20261215-075955")
        XCTAssertEqual(made[0].text("clip"), "clips/C6N/2026-12-15_07-59-55.mp4")
        XCTAssertTrue(made.allSatisfy { exists($0.text("clip")!) && $0.text("clip_status") == "ok" })
        let coverage = try XCTUnwrap(latest("coverage").first)
        XCTAssertEqual([coverage["clips_count"], coverage["person_events_count"], coverage["clip_fallback_reason"]], [.int(8), .int(40), .null])
        XCTAssertEqual([try job(m)["clips_status"], try job(m)["clips_done"]], [.string("done"), .int(8)])
        XCTAssertTrue(world.telegram.isEmpty)
    }

    func testFailedPlaybackFallsBackAndIsRetried() async throws {
        let camera = FakeCamera(), m = try ready(camera)
        try person(m, t("08:00:00"), "AL1")
        camera.broken = true
        try await finish(m)
        XCTAssertEqual([latest("video_clip")[0]["clip_status"], latest("video_clip")[0]["clip"]], [.string("failed"), .null])
        XCTAssertEqual(latest("coverage")[0].text("clip_fallback_reason"), "playback_unavailable")
        XCTAssertTrue(latest("coverage")[0]["gaps"]!.array!.contains { $0["reason"] == .string("playback_unavailable") })
        XCTAssertEqual([try job(m)["clips_status"], try job(m)["attempts"]], [.string("partial"), .int(1)])
        camera.broken = false
        clock.advance(20 * 60)
        try await finish(m)
        XCTAssertEqual(try job(m)["attempts"], .int(1))
        clock.advance(11 * 60)
        try await finish(m)
        XCTAssertEqual([try job(m)["clips_status"], try job(m)["attempts"]], [.string("done"), .int(2)])
        XCTAssertEqual([latest("coverage")[0]["clip_fallback_reason"], latest("coverage")[0]["clips_count"]], [.null, .int(1)])
    }

    func testMissingFFmpegAndStoppingMidway() async throws {
        let none = try ready(FakeCamera(), available: false)
        try person(none, t("08:00:00"), "AL1")
        try await finish(none)
        XCTAssertEqual(latest("coverage")[0].text("clip_fallback_reason"), "ffmpeg_missing")
        let camera = FakeCamera()
        camera.hang = true
        clips = ClipSource(available: { true }) { { _, window, dest in try await camera.record(dest, window) } }
        try none.daily.closedChanged([Self.today])
        let m = try make()
        try m.daily.tick()
        await m.stop()
        XCTAssertEqual(try job(m)["clips_status"], .string("running"))
        XCTAssertTrue(latest("video_clip").isEmpty)
        try m.daily.recover()
        XCTAssertEqual(try job(m)["clips_status"], .string("partial"))
    }
}
