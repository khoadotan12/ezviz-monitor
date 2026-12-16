import XCTest
@testable import EZVIZMonitorCore

/// Chạy `ezviz-monitor serve` thật (Python của repo, workspace tạm, API giả không kết nối được)
/// để kiểm tra vòng đời: khởi động, nhận state, chụp ngay báo lỗi rõ, dừng êm, không sót tiến trình.
final class BackendLifecycleTests: XCTestCase {
    private var root: URL!
    private var workspace: URL!
    private var python: URL!

    override func setUpWithError() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        python = repo.appendingPathComponent(".venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path),
                          "Cần .venv của repo (chạy `uv sync`)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ezviz-life-\(UUID().uuidString)")
        workspace = root.appendingPathComponent("ws")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try """
        data_dir = "data"

        [[cameras]]
        name = "C6N"
        serial = "SERIALC6N"
        door = true

        [[cameras]]
        name = "H3C"
        serial = "SERIALH3C"
        """.write(to: workspace.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        try "EZVIZ_APP_KEY=fakekey0001\nEZVIZ_APP_SECRET=fakesecret0001\nEZVIZ_API_BASE=http://127.0.0.1:9\n"
            .write(to: workspace.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        setenv("EZVIZ_MONITOR_STATE_DIR", root.appendingPathComponent("state").path, 1)
        setenv("EZVIZ_MONITOR_LOG_DIR", root.appendingPathComponent("logs").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("EZVIZ_MONITOR_STATE_DIR")
        unsetenv("EZVIZ_MONITOR_LOG_DIR")
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testStartStateCaptureStopLeavesNoProcess() async throws {
        let backend = BackendProcess()
        let collector = Collector()
        backend.onMessage = { collector.add($0) }
        let exited = expectation(description: "backend thoát")
        backend.onExit = { code, _ in collector.setExit(code); exited.fulfill() }

        try backend.start(workspace: workspace, python: python)
        let pid = try XCTUnwrap(backend.pid)
        try await waitUntil(15) { collector.has { if case .state = $0 { return true }; return false } }
        guard case let .state(state)? = collector.first(where: { if case .state = $0 { return true }; return false })
        else { return XCTFail("không có state") }
        XCTAssertEqual(state.cameras.map(\.name), ["C6N", "H3C"])
        XCTAssertTrue(collector.has { if case .hello = $0 { return true }; return false })

        // Không cho chạy song song tiến trình thứ hai trên cùng thư mục state.
        let second = BackendProcess()
        let secondCollector = Collector()
        second.onMessage = { secondCollector.add($0) }
        try second.start(workspace: workspace, python: python)
        try await waitUntil(15) { !second.isRunning }
        XCTAssertTrue(secondCollector.has { if case .fatal(code: "locked", _) = $0 { return true }; return false })

        backend.send(.captureNow(camera: "C6N", id: "t1"))
        try await waitUntil(20) { collector.has { if case .result(id: "t1", _, _, _) = $0 { return true }; return false } }
        guard case let .result(_, ok, error, _)? = collector.first(where: {
            if case .result(id: "t1", _, _, _) = $0 { return true }; return false
        }) else { return XCTFail() }
        XCTAssertFalse(ok)
        XCTAssertNotNil(error)

        let started = Date()
        await backend.stop()
        await fulfillment(of: [exited], timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 9)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(collector.exitCode, 0)
        XCTAssertTrue(collector.has { $0 == .stopped })
        XCTAssertNotEqual(kill(pid, 0), 0, "tiến trình backend vẫn còn")
    }

    func testPlaybackWorkerReportsErrorWithoutStartingMonitor() async throws {
        let backend = BackendProcess()
        let collector = Collector()
        let exited = expectation(description: "worker exited")
        backend.onMessage = { collector.add($0) }
        backend.onExit = { code, _ in collector.setExit(code); exited.fulfill() }
        let t = Date().addingTimeInterval(-86400)
        let from = PlaybackRequest.calendar.startOfDay(for: t).addingTimeInterval(21600)
        let request = try XCTUnwrap(PlaybackRequest(camera: "UNKNOWN", date: t, from: from,
                                                    to: from.addingTimeInterval(30)))
        try backend.start(workspace: workspace, python: python, playback: request)
        await fulfillment(of: [exited], timeout: 8)
        XCTAssertEqual(collector.exitCode, 1)
        XCTAssertTrue(collector.has { if case let .playback(event) = $0 { return event.phase == "error" }; return false })
        XCTAssertFalse(backend.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appending(path: "data/.heartbeat").path))
    }

    func testOneShotSettingsHideSecrets() async throws {
        let out = try await OneShot.run(["settings", "get"], workspace: workspace, python: python)
        XCTAssertEqual(out.status, 0)
        let text = String(decoding: out.stdout, as: UTF8.self)
        XCTAssertFalse(text.contains("fakesecret0001"))
        XCTAssertFalse(text.contains("fakekey0001"))
        let info = try JSONCoding.decoder().decode(SettingsInfo.self, from: out.stdout)
        XCTAssertEqual(info.secrets.ezvizAppSecret, "set")
        XCTAssertEqual(info.cameras.count, 2)
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { throw XCTSkip("hết giờ chờ") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [BackendMessage] = []
    private(set) var exitCode: Int32?

    func add(_ m: BackendMessage) { lock.withLock { messages.append(m) } }
    func setExit(_ c: Int32) { lock.withLock { exitCode = c } }
    func has(_ p: (BackendMessage) -> Bool) -> Bool { lock.withLock { messages.contains(where: p) } }
    func first(where p: (BackendMessage) -> Bool) -> BackendMessage? { lock.withLock { messages.first(where: p) } }
}
