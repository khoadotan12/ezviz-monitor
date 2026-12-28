import XCTest
@testable import EZVIZBackend

/// Theo test_serve, test_secret_scan, test_logging_setup.
final class ServeTests: MonitorCase {
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data) { lock.withLock { data.append(d) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
        var messages: [Record] { text.split(separator: "\n").compactMap { (try? JSONValue.parse(Data($0.utf8)))?.object } }
    }
    private var output = Output()

    private func start() -> (Server, Task<Int32, Never>) {
        let out = Output()
        output = out
        let server = Server(paths: paths, options: options(), output: out.add)
        return (server, Task { await server.run(tick: 0.02) })
    }

    private func wait(_ what: String, _ match: (Record) -> Bool) async throws -> Record {
        for _ in 0..<500 {
            if let m = output.messages.first(where: match) { return m }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("không thấy \(what): \(output.messages.compactMap { $0.text("type") })")
        throw CancellationError()
    }
    private func result(_ id: String) async throws -> Record { try await wait(id) { $0.text("type") == "result" && $0.text("id") == id } }

    func testHelloStateCommandsAndEOF() async throws {
        let (server, task) = start()
        let hello = try await wait("hello") { $0.text("type") == "hello" }
        XCTAssertEqual(hello["pid"], .int(Int(getpid())))
        let state = try await wait("state") { $0.text("type") == "state" }
        XCTAssertEqual(state["cameras"]?.array?.map { $0["name"]?.string }, ["C6N", "H3C"])
        XCTAssertNotNil(state.text("started_at"))
        server.receive(#"{"id":"1","cmd":"capture_now","camera":"H3C"}"#)
        let one = try await result("1")
        XCTAssertEqual(one["ok"], .bool(true))
        XCTAssertTrue(one["data"]?["image"]?.string?.hasPrefix("snapshots/H3C/") ?? false)
        server.receive(#"{"id":"2","cmd":"capture_now","camera":"NOPE"}"#)
        let two = try await result("2")
        XCTAssertEqual(two["ok"], .bool(false))
        XCTAssertTrue(two.text("error")?.contains("NOPE") ?? false)
        server.receive("không phải JSON")
        server.receive(#"{"id":"3","cmd":"bogus"}"#)
        let three = try await result("3")
        XCTAssertEqual(three.text("error"), "lệnh không hỗ trợ: bogus")
        server.receive(#"{"id":"4","cmd":"closed_days","days":["2026-12-16"],"closed":true}"#)
        let four = try await result("4")
        XCTAssertEqual(four["data"]?["changed"], .strings(["2026-12-16"]))
        XCTAssertTrue(try String(contentsOfFile: data + "/README_for_ChatGPT.md", encoding: .utf8).contains("Ngày quán nghỉ: 2026-12-16."))
        server.receive(nil)
        let code = await task.value
        XCTAssertEqual(code, 0)
        XCTAssertEqual(output.messages.last?.text("type"), "stopped")
        for secret in FakeWorld.secrets { XCTAssertFalse(output.text.contains(secret)) }
        XCTAssertFalse(MonitorLock.holder(paths.lock).running)
    }

    func testCleanupPromptReachesTheApp() async throws {
        clock.set("00:30:00")
        let old = try touch("snapshots/C6N/2026-12-11_08-00-00.jpg")
        let (server, task) = start()
        let state = try await wait("cleanup_prompt") { $0["cleanup_prompt"]?["id"] != nil }
        server.receive(#"{"id":"x","cmd":"cleanup","prompt":"khác","confirm":true}"#)
        let wrong = try await result("x")
        XCTAssertEqual(wrong["ok"], .bool(false))
        XCTAssertTrue(exists(old))
        let id = state["cleanup_prompt"]!["id"]!.string!
        server.receive(#"{"id":"y","cmd":"cleanup","prompt":"\#(id)","confirm":true}"#)
        let yes = try await result("y")
        XCTAssertEqual(yes["data"]?["deleted"], .int(1))
        XCTAssertFalse(exists(old))
        server.receive(#"{"cmd":"shutdown"}"#)
        let code = await task.value
        XCTAssertEqual(code, 0)
    }

    func testLockedAndBadConfigAreFatal() async throws {
        let held = try MonitorLock(path: paths.lock)
        let locked = await start().1.value
        XCTAssertEqual(locked, 4)
        XCTAssertEqual(output.messages.first?["code"], .string("locked"))
        XCTAssertEqual(output.messages.first?["pid"], .int(Int(getpid())))
        held.release()
        try project.write("config.toml", "retention_days = 0\n")
        let config = await start().1.value
        XCTAssertEqual(config, 2)
        XCTAssertEqual(output.messages.first?["code"], .string("config"))
    }

    func testStopDuringSlowNetworkEndsWithinAppsPatience() async throws {
        final class Slow: HTTPTransport, @unchecked Sendable {
            func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data) { try await Task.sleep(nanoseconds: 60_000_000_000); return (200, Data()) }
            func get(_ url: String) async throws -> HTTPReply { HTTPReply(status: 404, body: Data()) }
            func upload(_ url: String, form: [String: String], files: [UploadFile]) async throws -> (status: Int, body: Data) { (404, Data()) }
        }
        var o = options()
        o.http = Slow()
        let out = Output()
        output = out
        let server = Server(paths: paths, options: o, output: out.add), task = Task { await server.run(tick: 0.02) }
        _ = try await wait("state") { $0.text("type") == "state" }
        let from = Date()
        server.receive(nil)
        let code = await task.value
        XCTAssertEqual(code, 0)
        XCTAssertLessThan(Date().timeIntervalSince(from), 7)
        XCTAssertTrue(latest("event").isEmpty)
    }

    func testLogFileRotatesAndHidesSecrets() throws {
        Redactor.register("FAKESECRET5678wxyz")
        let file = try LogFile(directory: paths.logDir, maxBytes: 400, backups: 2)
        let id = Log.addSink(file.write)
        for i in 0..<20 { Log("serve").info("dòng \(i) FAKESECRET5678wxyz https://a.b/c?token=1") }
        Log.removeSink(id)
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.logDir).sorted()
        XCTAssertEqual(names, ["ezviz-monitor.log", "ezviz-monitor.log.1", "ezviz-monitor.log.2"])
        let text = try names.map { try String(contentsOfFile: paths.logDir + "/" + $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("INFO ezviz_monitor.serve: dòng 19 *** https://a.b/c?***"))
        XCTAssertFalse(text.contains("FAKESECRET"))
    }

    func testActivityCategories() {
        XCTAssertEqual(["snapshot", "closed_days", "retention", "monitor.retention", "monitor.health", "monitor.alarms", "ezviz.client", "notify.macos",
                        "serve", "monitor.daily"].map { ServeProcess.category("ezviz_monitor." + $0) },
                       ["snapshot", "lifecycle", "storage", "system", "camera", "alarm", "api", "notify", "lifecycle", "system"])
    }
}
