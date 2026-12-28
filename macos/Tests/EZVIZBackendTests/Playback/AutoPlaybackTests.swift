import XCTest
@testable import EZVIZBackend

/// Theo tests/integration/test_auto_playback.py (005 §2, §5, 010).
final class AutoPlaybackTests: MonitorCase {
    /// Thay bộ tải thật: ghi lại khung được xin, trả kết quả từng đoạn 5 phút theo kịch bản.
    private final class FakeSD: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(camera: String, start: Date, end: Date)] = []
        var calls: [(camera: String, start: Date, end: Date)] { lock.withLock { list } }
        var gaps: [String: [PlaybackDownloader.Interval]] = [:]
        var errors: [Error] = []
        var existing = false, networkLost = false, hang = false
        var reason = "Mất kết nối khi tải video."

        func run(_ camera: Camera, _ start: Date, _ end: Date) async throws -> AutoPlayback.Result {
            let error: Error? = lock.withLock {
                list.append((camera.name, start, end))
                return errors.isEmpty ? nil : errors.removeFirst()
            }
            if hang { try await Task.sleep(for: .seconds(60)) }
            if let error { throw error }
            let outcomes = try PlaybackDownloader.chunks(start, end).map { part -> PlaybackDownloader.Outcome in
                let missing = (gaps[camera.name] ?? []).filter { $0.start < part.end && $0.end > part.start }
                    .map { (start: max($0.start, part.start), end: min($0.end, part.end)) }
                return .init(start: part.start, end: part.end, new: !existing && missing.isEmpty, missing: missing, reason: missing.isEmpty ? "" : reason)
            }
            return .init(outcomes: outcomes, networkLost: networkLost)
        }
    }

    private var sd = FakeSD()
    private var saved: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        sd = FakeSD()
        saved = []
        try edit("auto = false", "auto = true")
        try edit("open_end = \"12:00\"", "open_end = \"13:30\"")
        let sd = sd
        playbackRunner = { camera, start, end, _, _ in try await sd.run(camera, start, end) }
    }

    private func onlyC6N() throws { try edit("serial = \"SERIALH3C\"", "serial = \"SERIALH3C\"\nauto_playback = false") }
    private func app(_ at: String) throws -> Monitor {
        clock.set(at)
        return try make(playback: PlaybackLink(changed: { [unowned self] in saved.append("\($0) \($1)") }))
    }
    /// Một lượt kiểm tra, chờ tải xong rồi ghi nhận kết quả.
    private func tick(_ m: Monitor, _ times: Int = 1) async throws {
        for _ in 0..<times {
            try await m.auto.tick()
            await m.auto.idle()
        }
        try await m.auto.tick()
        await m.auto.idle()
    }
    private func job(_ m: Monitor, _ start: String = "06:00", _ camera: String = "C6N", day: String = today) throws -> Record {
        try XCTUnwrap(try m.c.state.playbackJobs(day: day, camera: camera, start: start).first)
    }
    private var downloads: [String] { titles.filter { $0.lowercased().contains("video") } }
    private func at(_ time: String) -> Date { ShopTime.make("\(Self.today)T\(time):00")! }

    func testFifteenWindowsOncePastTheRecordingGuard() async throws {
        let m = try app("05:59:00"), windows = m.c.config.schedule.playbackWindows
        XCTAssertEqual([windows.count, windows[0].start, windows[14].end], [15, 360, 810])
        for w in windows {
            let end = ShopTime.at(Self.today, minutes: w.end)
            clock.set(ShopTime.naive(end + 7))
            try await tick(m)
            XCTAssertFalse(sd.calls.contains { $0.end == end })
            clock.set(ShopTime.naive(end + 8))
            try await tick(m, 2)
            XCTAssertEqual(sd.calls.filter { $0.end == end }.map(\.camera).sorted(), ["C6N", "H3C"])
        }
        clock.set("18:00:00")
        try await tick(m)
        XCTAssertEqual(sd.calls.count, 30)
        XCTAssertEqual(sd.calls.map(\.end).max(), at("13:30"))
        XCTAssertEqual(downloads.count, 15)
        XCTAssertEqual(downloads.first, "Đã tải xong video 06:00–06:30 · C6N 6/6 · H3C 6/6")
        XCTAssertEqual(downloads.last, "Đã tải xong video 13:00–13:30 · C6N 6/6 · H3C 6/6")
    }

    func testLateStartCatchesUpWithOneMessage() async throws {
        let m = try app("09:12:00")
        try await tick(m, 10)
        XCTAssertEqual(sd.calls.count, 12)
        XCTAssertEqual(downloads, ["Đã tải xong video 06:00–09:00 · C6N 36/36 · H3C 36/36"])
        clock.set("15:00:00")
        try await tick(m, 20)
        XCTAssertEqual(sd.calls.count, 30)
        XCTAssertEqual(downloads.last, "Đã tải xong video 09:00–13:30 · C6N 54/54 · H3C 54/54")
        try await tick(m, 5)
        XCTAssertEqual([sd.calls.count, downloads.count], [30, 2])
    }

    func testPartialWindowNamesTheHoleAndIsNotRetried() async throws {
        let m = try app("08:29:00")
        try await tick(m, 8)
        sd.gaps["H3C"] = [(at("08:15"), at("08:20"))]
        clock.set("08:30:08")
        try await tick(m, 2)
        XCTAssertEqual(downloads.last, "Video 08:00–08:30 còn thiếu · C6N đủ · H3C thiếu 08:15–08:20")
        let row = try job(m, "08:00", "H3C")
        XCTAssertEqual([row["status"], row["segments_ok"], row["segments_total"]], [.string("partial"), .int(5), .int(6)])
        XCTAssertEqual(row.text("missing"), #"[["2026-12-15T08:15:00+07:00","2026-12-15T08:20:00+07:00"]]"#)
        let ran = sd.calls.count
        for _ in 0..<10 { clock.advance(60); try await tick(m) }
        XCTAssertEqual(sd.calls.count, ran)
        XCTAssertTrue(m.auto.live().isEmpty)
    }

    func testTransientFailureIsPostponedThenOneMessage() async throws {
        try onlyC6N()
        let m = try app("07:00:08")
        sd.errors = [PlaybackError("Mất kết nối khi tải video.")]
        try await tick(m, 3)
        XCTAssertEqual(downloads, [])
        XCTAssertEqual([try job(m)["status"], try job(m)["deferrals"]], [.string("pending"), .int(1)])
        clock.advance(300)
        try await tick(m)
        XCTAssertEqual(try job(m)["status"], .string("pending"))
        clock.advance(360)
        try await tick(m, 2)
        XCTAssertEqual(downloads, ["Đã tải xong video 06:00–07:00 · C6N 12/12"])
    }

    func testGivesUpAfterSixPostponements() async throws {
        try onlyC6N()
        let m = try app("06:30:08")
        try m.c.state.updateCamera("SERIALC6N", ["online": .int(0)])
        for _ in 0..<7 { try await tick(m); clock.advance(601) }
        let row = try job(m)
        XCTAssertEqual([row["status"], row["message"], row["segments_total"]], [.string("failed"), .string("camera đang offline"), .int(6)])
        try await tick(m)
        XCTAssertTrue(sd.calls.isEmpty)
        XCTAssertEqual(downloads.first, "Không tải được video 06:00–06:30 · C6N thiếu 06:00–06:30")
    }

    func testLostNetworkNeverUsesUpAttempts() async throws {
        try onlyC6N()
        let m = try app("06:30:08")
        sd.errors = (0..<20).map { _ in PlaybackError("mất mạng", networkLost: true) }
        for _ in 0..<20 { try await tick(m); clock.advance(61) }
        XCTAssertEqual([try job(m)["status"], try job(m)["deferrals"]], [.string("pending"), .int(0)])
        XCTAssertTrue(try job(m).text("message")!.contains("chờ có mạng lại"))
        XCTAssertEqual(sd.calls.count, 20)
        try await tick(m)
        XCTAssertEqual(try job(m)["status"], .string("done"))
        XCTAssertEqual(downloads, ["Đã tải xong video 06:00–06:30 · C6N 6/6"])
    }

    func testNetworkLostHalfwayResumesTheRest() async throws {
        try onlyC6N()
        let m = try app("06:30:08")
        sd.gaps["C6N"] = [(at("06:15"), at("06:30"))]
        sd.networkLost = true
        try await tick(m)
        XCTAssertEqual([try job(m)["status"], try job(m)["new_files"], try job(m)["deferrals"]], [.string("pending"), .int(3), .int(0)])
        XCTAssertEqual(saved, ["C6N 2026-12-15"])
        XCTAssertEqual(downloads, [])
        (sd.networkLost, sd.existing) = (false, true)
        clock.advance(61)
        try await tick(m, 2)
        XCTAssertEqual([try job(m)["status"], try job(m)["new_files"]], [.string("partial"), .int(3)])
        XCTAssertEqual(downloads, ["Video 06:00–06:30 còn thiếu · C6N thiếu 06:15–06:30"])
    }

    func testAlreadyDownloadedWindowIsSilent() async throws {
        sd.existing = true
        let m = try app("06:30:08")
        try await tick(m, 2)
        XCTAssertEqual([sd.calls.count, downloads.count], [2, 0])
        XCTAssertEqual(try job(m)["status"], .string("done"))
    }

    func testStopCancelsAndTheNextRunResumes() async throws {
        try onlyC6N()
        sd.hang = true
        let m = try app("06:30:08")
        try await m.auto.tick()
        XCTAssertTrue(m.auto.isDownloading(Self.today) && m.auto.isBusy(folder: "playback/C6N/\(Self.today)"))
        XCTAssertEqual(m.auto.live()["C6N"]?["window"], .string("06:00–06:30"))
        await m.stop()
        XCTAssertEqual(try job(m)["status"], .string("pending"))
        XCTAssertEqual(downloads, [])
        sd.hang = false
        try m.c.state.updatePlaybackJob(Self.today, camera: "C6N", start: "06:00", ["status": .string("running")])
        clock.advance(30)
        let again = try make()
        try again.auto.start()
        try await tick(again)
        XCTAssertEqual(try job(again)["status"], .string("done"))
        XCTAssertEqual(downloads, ["Đã tải xong video 06:00–06:30 · C6N 6/6"])
    }

    func testClosingTheDayStopsDownloadsAndReopeningCatchesUp() async throws {
        sd.hang = true
        let m = try app("08:00:08")
        try await m.auto.tick()
        XCTAssertEqual(m.auto.live().count, 2)
        _ = try m.closed.change(.strings([Self.today]), closed: .bool(true))
        try await tick(m)
        XCTAssertEqual(try m.c.state.playbackJobs(day: Self.today).count, 0)
        XCTAssertEqual(downloads, [])
        let ran = sd.calls.count
        clock.set("09:00:08")
        try await tick(m, 2)
        XCTAssertEqual(sd.calls.count, ran)
        sd.hang = false
        _ = try m.closed.change(.strings([Self.today]), closed: .bool(false))
        try await tick(m, 8)
        XCTAssertEqual(downloads.last, "Đã tải xong video 06:00–09:00 · C6N 36/36 · H3C 36/36")
    }

    func testWakeRetriesWaitingWindowNow() async throws {
        try onlyC6N()
        let m = try app("06:30:08")
        try m.c.state.updateCamera("SERIALC6N", ["online": .int(0)])
        try await tick(m)
        XCTAssertEqual(try job(m)["message"], .string("camera đang offline"))
        try m.c.state.updateCamera("SERIALC6N", ["online": .int(1)])
        clock.advance(60)
        try m.auto.onWake()
        try await tick(m)
        XCTAssertEqual(sd.calls.count, 1)
    }

    func testFullDiskPostpones() async throws {
        freeGB = 5.5
        let m = try app("06:30:08")
        try await tick(m)
        XCTAssertTrue(sd.calls.isEmpty)
        XCTAssertEqual(try job(m)["message"], .string("ổ đĩa chỉ còn 5.5 GB, chưa đủ chỗ để tải video"))
    }

    func testOldWindowExpiresOnlyAtTheCleanupDay() async throws {
        try onlyC6N()
        let m = try app("05:00:00")
        for day in ["2026-12-11", "2026-12-12"] {
            let row: Record = ["camera": .string("C6N"), "window_start": .string("06:00"), "window_end": .string("06:30")]
            XCTAssertEqual(try m.c.state.addPlaybackBatch(day, day: day, kind: "live", at: day + "T06:30:08+07:00", [row]), 1)
        }
        try await tick(m)
        XCTAssertEqual(try job(m, day: "2026-12-11")["status"], .string("expired"))
        XCTAssertEqual(try job(m, day: "2026-12-12")["status"], .string("done"))
    }

    func testDashboardStatus() async throws {
        let m = try app("08:31:00")
        try await tick(m, 6)
        let live = StatusBuilder.Live(playback: m.auto.live(), savedAt: m.auto.savedAt)
        let state = try StatusBuilder(config: m.c.config, state: m.c.state, now: clock.now(), live: live).snapshot()
        let c6n = try XCTUnwrap(state["cameras"]?.array?.first?["auto_playback"])
        XCTAssertEqual([c6n["today_done"], c6n["today_windows"], c6n["next_run_at"]], [.int(5), .int(15), .string("2026-12-15T09:00:08+07:00")])
        XCTAssertEqual([c6n["last"]?["status"], c6n["saved_at"]], [.string("done"), .string("2026-12-15T08:31:00+07:00")])
    }
}
