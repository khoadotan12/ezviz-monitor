import XCTest
@testable import EZVIZBackend

/// Theo tests/unit/test_playback.py (003, 005).
final class PlaybackDownloaderTests: XCTestCase {
    typealias Interval = PlaybackDownloader.Interval
    private static let header = Data([0x46, 0x4C, 0x56, 1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
    private static func frame(_ ms: Int, packet: UInt8 = 1) -> Data {
        func big(_ n: Int, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(n >> ($0 * 8) & 0xFF) } }
        let tag = [9] + big(6, 3) + big(ms & 0xFFFFFF, 3) + [UInt8(ms >> 24)] + [0, 0, 0] + [0x1C, packet, 0, 0, 0, 0]
        return Data(tag + big(tag.count, 4))
    }
    private static func flv<S: Sequence>(_ seconds: S) -> Data where S.Element == Int { seconds.reduce(header) { $0 + frame($1 * 1000) } }
    private static func t(_ clock: String) -> Date { ShopTime.make("2026-12-16T" + clock)! }

    /// Camera và máy chủ video giả: mỗi lần mở luồng lấy câu trả lời kế tiếp.
    private final class Relay: HTTPTransport, @unchecked Sendable {
        enum Reply { case video(Data), cut(Data, NetworkError.Kind), status(Int), refuse(NetworkError.Kind) }
        private let lock = NSLock()
        private var forms: [[String: String]] = [], opened = 0, open = 0
        private(set) var mostOpen = 0
        var code: (([String: String]) -> String)?
        var reply: (Int) -> Reply = { _ in .refuse(.other) }
        /// Chỉ gửi video khi đã có chừng này luồng cùng mở.
        var together = 0
        var asked: [[String: String]] { lock.withLock { forms } }

        func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data) {
            if url.hasSuffix("token/get") {
                return (200, Data(#"{"code":"200","data":{"accessToken":"at.FAKE","areaDomain":"https://vung.test","expireTime":99999999999999}}"#.utf8))
            }
            lock.withLock { forms.append(form) }
            return (200, Data(#"{"code":"\#(code?(form) ?? "200")","msg":"x","data":{"url":"https://test.invalid/a.flv?sign=PRIVATE"}}"#.utf8))
        }
        func get(_: String) async throws -> HTTPReply { throw NetworkDown() }
        func upload(_: String, form _: [String: String], files _: [UploadFile]) async throws -> (status: Int, body: Data) { throw NetworkDown() }
        func stream(_: String, timeout _: TimeInterval) async throws -> HTTPStream {
            let n = lock.withLock { opened += 1; open += 1; mostOpen = max(mostOpen, open); return opened - 1 }
            func error(_ kind: NetworkError.Kind) -> NetworkError { NetworkError(description: "private-url", kind: kind) }
            let (chunks, out) = AsyncThrowingStream<Data, Error>.makeStream()
            let closed: @Sendable () -> Void = { [self] in lock.withLock { open -= 1 } }
            switch reply(n) {
            case let .refuse(kind): closed(); throw error(kind)
            case let .status(code): out.finish(); return HTTPStream(status: code, chunks: chunks, cancel: closed)
            case let .cut(data, kind): out.yield(data); out.finish(throwing: error(kind))
            case let .video(data):
                let wanted = n < together ? together : 0
                Task { [self] in
                    while lock.withLock({ mostOpen }) < wanted { try? await Task.sleep(for: .milliseconds(5)) }
                    out.yield(data)
                    out.finish()
                }
            }
            return HTTPStream(status: 200, chunks: chunks, cancel: closed)
        }
    }

    private final class FakeTools: VideoTools, @unchecked Sendable {
        private let lock = NSLock()
        private var made: [(seconds: Double, span: Span?)] = []
        var length = 308.0
        var converted: [(seconds: Double, span: Span?)] { lock.withLock { made } }
        func info(_: String) async throws -> (codec: String, duration: Double) { ("h264", length) }
        func convert(_ source: String, to target: String, seconds: Double, span: Span?) async throws -> Double {
            XCTAssertGreaterThan(try Data(contentsOf: URL(fileURLWithPath: source)).count, 13)
            lock.withLock { made.append((seconds, span)) }
            try Data("video".utf8).write(to: URL(fileURLWithPath: target))
            return seconds
        }
    }

    private final class Messages: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(phase: String, message: String, progress: Double)] = []
        var all: [(phase: String, message: String, progress: Double)] { lock.withLock { list } }
        func add(_ phase: String, _ message: String, _ progress: Double) { lock.withLock { list.append((phase, message, progress)) } }
    }

    private var project: TempProject!
    private var relay = Relay(), tools = FakeTools(), messages = Messages()
    private let camera = Camera(name: "C6N", serial: "demo")
    private var folder: String { project.path + "/out" }

    override func setUpWithError() throws {
        project = try TempProject()
        (relay, tools, messages) = (Relay(), FakeTools(), Messages())
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    private func session(_ limit: Int = 8, delay: @escaping @Sendable (Int) -> Double = { _ in 0 }) -> PlaybackSession {
        let secrets = Secrets(appKey: "k", appSecret: "s", apiBase: "https://api.test")
        return PlaybackSession(client: EzvizClient(secrets: secrets, http: relay), slots: StreamSlots(folder: project.path + "/slots"), limit: limit,
                               tools: tools, retryDelay: delay)
    }
    private func run(_ from: String, _ to: String, _ s: PlaybackSession? = nil) async throws -> [PlaybackDownloader.Outcome] {
        let messages = messages
        return try await PlaybackDownloader(session: s ?? session(), camera: camera, folder: folder, minFreeGB: 0) { messages.add($0, $1, $2) }
            .run(PlaybackDownloader.chunks(Self.t(from), Self.t(to)))
    }
    private func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder).sorted()) ?? [] }
    private func missing(_ out: [PlaybackDownloader.Outcome]) -> [String] { out.flatMap(\.missing).map(PlaybackDownloader.range) }

    // MARK: FLV

    private func write(_ chunks: [Data], seconds: Double, minimum: Double? = nil) throws -> (Double, [Span], Data) {
        let path = project.path + "/x.flv"
        FileManager.default.createFile(atPath: path, contents: nil)
        let file = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        defer { try? file.close() }
        let w = FLVWriter(out: file, seconds: seconds, minimum: minimum ?? seconds)
        for chunk in chunks where try w.feed(chunk) { return (w.recorded, w.spans, try Data(contentsOf: URL(fileURLWithPath: path))) }
        return (try w.finish(), w.spans, try Data(contentsOf: URL(fileURLWithPath: path)))
    }

    func testRepeatedHeadersAndChunkBoundaries() throws {
        let media = Self.header + Self.frame(0, packet: 0) + Self.frame(0) + Self.frame(1400) + Self.frame(0, packet: 0) + Self.frame(2100)
        let data = media + Data("unfinished".utf8)
        let chunks = stride(from: 0, to: data.count, by: 3).map { Data(data[$0..<min($0 + 3, data.count)]) }
        XCTAssertEqual(try write(chunks, seconds: 2).2, media)
    }

    func testDamagedOrShortStreamIsRejected() throws {
        let h = Self.header, f = Self.frame
        for data in [h + f(0, 1), Data("bad response bad response ".utf8), h + f(0, 1) + f(1200, 1).dropLast(2), h + f(0, 1).dropLast() + Data("x".utf8)] {
            XCTAssertThrowsError(try write([data], seconds: 2))
        }
        XCTAssertEqual(try write([h + f(0, 1) + f(5000, 1)], seconds: 5).1, [Span(begin: 0, end: 0), Span(begin: 5, end: 5)])
        XCTAssertThrowsError(try write([Self.flv([10, 11, 3])], seconds: 9)) { XCTAssertEqual("\($0)", "Đồng hồ video bị đặt lại.") }
    }

    func testReadsFullTailButAcceptsTheMinimum() throws {
        XCTAssertEqual(try write([Self.flv(0..<45)], seconds: 42, minimum: 38).0, 42)
        XCTAssertEqual(try write([Self.flv(0..<39)], seconds: 42, minimum: 38).0, 38)
        XCTAssertThrowsError(try write([Self.flv(0..<30)], seconds: 42, minimum: 38)) { XCTAssertEqual("\($0)", "Luồng dừng sớm ở 29.0/38.0 giây.") }
    }

    // MARK: luồng

    func testChunks() throws {
        let parts = try PlaybackDownloader.chunks(Self.t("06:00:00"), Self.t("09:00:00"))
        XCTAssertEqual(parts.count, 36)
        XCTAssertTrue(zip(parts, parts.dropFirst()).allSatisfy { $0.end == $1.start })
        XCTAssertThrowsError(try PlaybackDownloader.chunks(Self.t("06:00:00"), Self.t("06:00:00")))
    }

    func testAsksForSDCardAndNegotiatesSpeedOnce() async throws {
        for (accepted, expected) in [(4, ["4", "4"]), (2, ["4", "2", "2"]), (1, ["4", "2", nil, nil])] {
            relay = Relay()
            relay.code = { Int($0["playbackSpeed"] ?? "1")! > accepted ? "10001" : "200" }
            let s = session()
            for _ in 0..<2 { _ = try await s.url(camera, Self.t("06:00:00"), Self.t("06:00:30")) }
            XCTAssertEqual(relay.asked.map { $0["playbackSpeed"] }, expected)
        }
        let form = relay.asked[0]
        XCTAssertEqual(["type", "protocol", "quality", "supportH265"].map { form[$0] }, ["2", "4", "1", "1"])
        XCTAssertEqual([form["startTime"], form["stopTime"]], ["2026-12-16 06:00:00", "2026-12-16 06:00:30"])
        relay = Relay()
        relay.code = { _ in "20007" }
        do { _ = try await session().url(camera, Self.t("06:00:00"), Self.t("06:00:30")); XCTFail("phải báo lỗi") } catch { XCTAssertEqual((error as? EzvizError)?.code, "20007") }
        XCTAssertEqual(relay.asked.count, 1)
    }

    func testEightStreamsAtOnceAndSteadyProgress() async throws {
        relay.together = 8
        relay.reply = { _ in .video(Self.flv(0..<313)) }
        let s = session(), out = try await run("06:00:00", "06:40:10", s)
        XCTAssertTrue(out.allSatisfy { $0.ok && $0.new })
        XCTAssertEqual([out.count, files().count, relay.mostOpen, s.active], [9, 9, 8, 0])
        let progress = messages.all.map(\.progress)
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertEqual(progress.last!, 1, accuracy: 1e-9)
        XCTAssertEqual(messages.all.filter { $0.phase == "segment" }.count, 9)
        XCTAssertTrue(messages.all.allSatisfy { !$0.message.contains("PRIVATE") })
    }

    func testBusyCardLowersTheLimitWithoutClosingOthers() async throws {
        relay.reply = { $0 == 2 ? .status(503) : .video(Self.flv(0..<5)) }
        let s = session()
        let (a, b) = (Self.t("06:00:00"), Self.t("06:05:00"))
        try await s.withStream(camera, a, b) { _ in
            try await s.withStream(camera, a, b) { second in
                do { try await s.withStream(camera, a, b) { _ in XCTFail("không được mở") } } catch { XCTAssertTrue("\(error)".contains("camera đang bận")) }
                XCTAssertEqual([s.limit, s.active], [2, 2])
                var bytes = 0
                for try await chunk in second.chunks { bytes += chunk.count }
                XCTAssertGreaterThan(bytes, 0)
            }
        }
        XCTAssertEqual(s.active, 0)
    }

    func testSlotsAreSharedThroughLockFiles() async throws {
        let folder = project.path + "/slots", one = StreamSlots(folder: folder, count: 1)
        let held = try await one.take()
        let waiting = Task { try await StreamSlots(folder: folder, count: 1).take() }
        try await Task.sleep(for: .milliseconds(100))
        held.release()
        let next = try await waiting.value
        next.release()
        let again = try await one.take(), cancelled = Task { try await one.take() }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("phải bị huỷ") } catch { XCTAssertTrue(error is CancellationError) }
        again.release()
    }

    // MARK: thử lại và phần thiếu

    func testGapKeepsBothSidesRetriesOnlyTheHoleAndResumes() async throws {
        // 4 giây đầu + 30 giây cần lấy + phần đuôi. Mốc hình thiếu [14, 24] là 06:00:10–06:00:20.
        let replies = [Self.flv([Int](0..<15) + [Int](24..<43))] + Array(repeating: Self.flv([0]), count: 3) + [Self.flv(0..<23)]
        relay.reply = { .video(replies[$0]) }
        tools.length = 14
        let first = try await run("06:00:00", "06:00:30")
        XCTAssertEqual(missing(first), ["06:00:10–06:00:20"])
        XCTAssertTrue(first[0].new && !first[0].ok)
        XCTAssertTrue(first[0].reason.hasPrefix("Đã thử lại 3 lần. Bỏ qua 06:00:10–06:00:20."))
        XCTAssertEqual(tools.converted.map(\.span), [Span(begin: 0, end: 14), Span(begin: 24, end: 42)])
        XCTAssertEqual(files(), ["C6N_20261216_060000-060010_partial.mp4", "C6N_20261216_060020-060030_partial.mp4"])
        XCTAssertEqual(relay.asked.count, 4)
        let second = try await run("06:00:00", "06:00:30"), third = try await run("06:00:00", "06:00:30")
        XCTAssertTrue(second[0].ok && second[0].new && third[0].ok && !third[0].new)
        XCTAssertEqual(relay.asked.count, 5)
        for form in relay.asked.dropFirst() { XCTAssertEqual([form["startTime"], form["stopTime"]], ["2026-12-16 06:00:06", "2026-12-16 06:00:28"]) }
    }

    func testLostConnectionKeepsPrefixAndFetchesTheTail() async throws {
        relay.reply = { $0 == 0 ? .cut(Self.flv(0..<11) + Data("truncated".utf8), .other) : .video(Self.flv(0..<27)) }
        let out = try await run("06:00:00", "06:00:20")
        XCTAssertTrue(out[0].ok)
        XCTAssertEqual(relay.asked.last?["startTime"], "2026-12-16 06:00:02")
        XCTAssertEqual(files(), ["C6N_20261216_060000-060006_partial.mp4", "C6N_20261216_060006-060020_partial.mp4"])
    }

    func testWholeSegmentUsesRecordedLength() async throws {
        relay.reply = { _ in .video(Self.flv(0..<45)) }
        _ = try await run("06:00:00", "06:00:30")
        XCTAssertEqual(tools.converted.map(\.seconds), [42])
        XCTAssertEqual(files(), ["C6N_20261216_060000-060030.mp4"])
    }

    func testTimeoutAfterTheRequiredLengthIsFine() async throws {
        relay.reply = { _ in .cut(Self.flv(0..<39), .timeout) }
        let got = try await session().download(camera, Self.t("06:00:00"), Self.t("06:00:30"), to: folder + "/s.flv") { _ in }
        XCTAssertEqual([got.reason, "\(got.seconds)", "\(got.spans.count)"], ["", "38.0", "1"])
    }

    func testGivesUpAfterThreeRetriesAndLeavesNothingBehind() async throws {
        relay.reply = { _ in .refuse(.timeout) }
        let out = try await run("06:00:00", "06:00:10")
        XCTAssertEqual(relay.asked.count, 4)
        XCTAssertTrue(out[0].reason.contains("Chờ luồng") && !out[0].new)
        XCTAssertEqual(files(), [])
    }

    func testFailedSegmentsDoNotStopTheQueue() async throws {
        relay.reply = { $0 < 8 ? .cut(Self.flv([0]), .other) : .video(Self.flv(0..<313)) }
        let out = try await run("06:00:00", "06:15:00", session(1))
        XCTAssertEqual(missing(out), ["06:00:00–06:05:00", "06:05:00–06:10:00"])
        XCTAssertEqual(relay.asked.map { $0["startTime"]!.suffix(5) }, Array(repeating: "59:56", count: 4) + Array(repeating: "04:56", count: 4) + ["09:56"])
        XCTAssertEqual(files(), ["C6N_20261216_061000-061500.mp4"])
        XCTAssertFalse(messages.all.contains { $0.message.contains("private-url") })
    }

    func testMacOfflineIsNoted() async throws {
        relay.reply = { _ in .refuse(.offline) }
        let s = session()
        _ = try await run("06:00:00", "06:00:10", s)
        XCTAssertTrue(s.offline)
    }

    func testExistingFilesAreKept() async throws {
        let saved = folder + "/C6N_20261216_060000-060500.mp4"
        try project.write("out/C6N_20261216_060000-060500.mp4", "existing")
        let kept = try await run("06:00:00", "06:05:00")
        XCTAssertTrue(kept[0].ok && !kept[0].new && relay.asked.isEmpty)
        tools.length = 100
        let short = try await run("06:00:00", "06:05:00")
        XCTAssertEqual(short[0].reason, "File trùng tên chưa đủ thời lượng. Hãy đổi tên file cũ.")
        XCTAssertEqual(try String(contentsOfFile: saved, encoding: .utf8), "existing")
    }

    func testRepeatedLeadInDoesNotShrinkAHole() async throws {
        try project.write("out/C6N_20261216_060000-060010_partial.mp4", "saved")
        tools.length = 14
        relay.reply = { _ in .cut(Self.flv(0..<8), .timeout) }  // 06:00:06–06:00:13: chỉ 3 giây trong chỗ thiếu
        let out = try await run("06:00:00", "06:00:20")
        XCTAssertEqual(missing(out), ["06:00:10–06:00:20"])
        XCTAssertEqual(relay.asked.count, 4)
        XCTAssertTrue(tools.converted.isEmpty)
    }

    func testCancelKeepsFinishedPartsAndRemovesWorkFolders() async throws {
        relay.reply = { _ in .cut(Self.flv(0..<20), .timeout) }
        let s = session(1) { _ in 60 }, task = Task { try await run("06:00:00", "06:05:00", s) }
        while files().allSatisfy({ !$0.hasSuffix("_partial.mp4") }) { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        do { _ = try await task.value; XCTFail("phải bị huỷ") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(files(), ["C6N_20261216_060000-060015_partial.mp4"])
        XCTAssertEqual(s.active, 0)
    }

    func testStaleWorkFoldersAreRemoved() throws {
        for name in [".download-old", ".download-new"] { try project.write("out/\(name)/source.flv", "x") }
        try project.write("out/C6N_20261216_060000-060500.mp4", "video")
        let past = Date(timeIntervalSince1970: 1_000_000)
        for path in ["/source.flv", ""] { try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: folder + "/.download-old" + path) }
        PlaybackDownloader.removeStaleWork(folder)
        XCTAssertEqual(files(), [".download-new", "C6N_20261216_060000-060500.mp4"])
    }

    // MARK: ffmpeg thật

    func testRealFFmpegDoesNotFreezeAcrossAGap() async throws {
        try XCTSkipUnless(FFmpeg.available, "cần ffmpeg và ffprobe")
        let source = project.path + "/jump.flv", copy = project.path + "/copy.flv"
        let made = try await Tool.run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=15:duration=4", "-vf",
                                                 "setpts='PTS+if(gte(T,2),5/TB,0)'", "-fps_mode", "vfr", "-c:v", "libx264", "-bf", "0", "-g", "15", source], timeout: 60)
        XCTAssertEqual(made.code, 0)
        FileManager.default.createFile(atPath: copy, contents: nil)
        let file = try XCTUnwrap(FileHandle(forWritingAtPath: copy)), w = FLVWriter(out: file, seconds: 9, minimum: 8)
        _ = try w.feed(Data(contentsOf: URL(fileURLWithPath: source)))
        XCTAssertEqual(w.spans.count, 2)
        for (i, span) in w.spans.enumerated() {
            let length = try await FFmpeg().convert(copy, to: "\(project.path)/\(i).mp4", seconds: span.end - span.begin, span: span)
            XCTAssertEqual(length, 2, accuracy: 0.2)
        }
    }

    func testToolStopsOnCancelAndTimeout() async throws {
        try XCTSkipUnless(FFmpeg.available, "cần ffmpeg và ffprobe")
        let endless = ["-v", "error", "-re", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=5", "-f", "null", "-"]
        let began = Date(), task = Task { try await Tool.run("ffmpeg", endless, timeout: 60) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do { _ = try await task.value; XCTFail("phải bị huỷ") } catch { XCTAssertTrue(error is CancellationError) }
        do { _ = try await Tool.run("ffmpeg", endless, timeout: 0.3); XCTFail("phải quá giờ") } catch { XCTAssertTrue(error is Tool.Timeout) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    // MARK: lệnh tải tay

    func testManualExportReportsAndNeverEchoesTheAddress() async throws {
        try XCTSkipUnless(FFmpeg.available, "cần ffmpeg và ffprobe")
        try project.write(".env", "EZVIZ_APP_KEY=FAKEAPPKEY1234abcd\nEZVIZ_APP_SECRET=FAKESECRET5678wxyz\n")
        try project.write("config.toml", "data_dir = \"data\"\n[disk]\nmin_free_gb = 0\n[[cameras]]\nname = \"C6N\"\nserial = \"demo\"\ndoor = true\n")
        let paths = Paths(project: project.path, stateDir: project.path + "/state", logDir: project.path + "/logs"), relay = relay, tools = tools, messages = messages
        func export(_ camera: String, _ from: String, _ to: String) async -> Int32 {
            let r = ManualPlayback.Request(camera: camera, day: "2026-12-16", from: from, to: to)
            return await ManualPlayback.run(emit: { messages.add($0, $1, $2) }) {
                try await ManualPlayback.export(r, paths: paths, http: relay, tools: tools, retryDelay: { _ in 0 }) { messages.add($0, $1, $2) }
            }
        }
        relay.reply = { _ in .video(Self.flv(0..<45)) }
        var code = await export("C6N", "06:00:00", "06:00:30")
        XCTAssertEqual(code, 0)
        XCTAssertEqual(messages.all.last?.message, "C6N · 2026-12-16 · 06:00:00–06:00:30 · Đã có đủ 1 khoảng video.")
        relay.reply = { _ in .cut(Data(), .other) }
        code = await export("C6N", "06:01:00", "06:01:30")
        XCTAssertEqual(code, 1)
        XCTAssertEqual(messages.all.last?.message, "Đã xử lý xong. Bỏ qua 1 khoảng còn thiếu. Xem chi tiết trong Các khoảng bị thiếu.")
        code = await export("LẠ", "06:00:00", "06:00:30")
        XCTAssertEqual([code, messages.all.last?.phase == "error" ? 1 : 0], [1, 1])
        code = await ManualPlayback.run(emit: { messages.add($0, $1, $2) }) { throw StateError(description: "https://example.com/?signed=abc") }
        XCTAssertEqual(messages.all.last?.message, "Không thể tải video (StateError). Kiểm tra cấu hình, thẻ nhớ và ổ đĩa.")
        XCTAssertFalse(messages.all.contains { $0.message.contains("PRIVATE") || $0.message.contains("signed") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.stateDB))
    }
}
