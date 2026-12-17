import Foundation
import XCTest
@testable import EZVIZMonitorCore

/// Test tích hợp Codex bằng CLI giả (script shell tạm). Không gửi tin nào vào Codex thật.
final class CodexTests: XCTestCase {
    private var root: URL!
    private let thread = "11111111-2222-3333-4444-555555555555"

    override func setUpWithError() throws {
        // Đường dẫn có dấu cách và tiếng Việt.
        root = FileManager.default.temporaryDirectory
            .appending(path: "Codex thử nghiệm \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Tiện ích

    private func sq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private struct FakeCLI {
        let exe: String
        let log: URL
        /// Đối số của lần gọi `codex queue` (không tính --help), tách theo NUL.
        func queueCalls() -> [[String]] {
            guard let data = try? Data(contentsOf: log) else { return [] }
            return String(decoding: data, as: UTF8.self)
                .components(separatedBy: "\u{1E}")
                .filter { !$0.isEmpty }
                .map { $0.components(separatedBy: "\u{0}").filter { !$0.isEmpty } }
        }
    }

    private func makeCLI(login: String = "Logged in using ChatGPT",
                         hasQueue: Bool = true,
                         queueStdout: String = "Queued message abc for thread x\n",
                         queueStderr: String = "",
                         queueExit: Int32 = 0) throws -> FakeCLI {
        let dir = root.appending(path: "bin có dấu cách")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let exe = dir.appending(path: "codex")
        let log = root.appending(path: "queue calls.log")
        let help = hasQueue
            ? "printf '%s\\n' 'Usage: codex queue [OPTIONS] --thread <THREAD> --message <TEXT>' '      --thread <THREAD>' '      --message <TEXT>' '      --resume'; exit 0"
            : "echo \"error: unrecognized subcommand 'queue'\" >&2; exit 2"
        let script = """
        #!/bin/sh
        LOG=\(sq(log.path))
        if [ "$1" = "--version" ]; then echo "codex-cli 0.0.0-test"; exit 0; fi
        if [ "$1" = "login" ] && [ "$2" = "status" ]; then printf '%s\\n' \(sq(login)); exit 0; fi
        if [ "$1" = "queue" ] && [ "$2" = "--help" ]; then \(help); fi
        if [ "$1" = "queue" ]; then
          for a in "$@"; do printf '%s\\0' "$a" >> "$LOG"; done
          printf '\\036' >> "$LOG"
          printf '%s' \(sq(queueStdout))
          printf '%s' \(sq(queueStderr)) >&2
          exit \(queueExit)
        fi
        exit 64
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        return FakeCLI(exe: exe.path, log: log)
    }

    private func codexHome(withThread: Bool = true, archived: Bool = false) throws -> URL {
        let home = root.appending(path: "codex-home")
        let sessions = home.appending(path: archived ? "archived_sessions" : "sessions/2026/12/16")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        if withThread {
            try Data("{}\n".utf8).write(to: sessions.appending(path: "rollout-2026-12-16T08-00-00-\(thread).jsonl"))
        }
        return home
    }

    private func dataDir(events day: String? = "2026-12-16") throws -> URL {
        let dir = root.appending(path: "Dữ liệu camera/data")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var lines = #"{"id":"a","type":"status","date":"2026-12-10"}"# + "\n"
        if let day { lines += #"{"id":"b","type":"scheduled","date":"\#(day)"}"# + "\n" }
        try Data(lines.utf8).write(to: dir.appending(path: "events.jsonl"))
        return dir
    }

    private func service(home: URL) -> CodexIntegrationService {
        CodexIntegrationService(environment: ["CODEX_HOME": home.path, "PATH": ""], home: root.path)
    }

    private func settings(_ cli: FakeCLI, thread: String? = nil, enabled: Bool = true) -> CodexSettings {
        CodexSettings(enabled: enabled, executablePath: cli.exe, threadID: thread ?? self.thread)
    }

    /// 16/12/2026 08:30 giờ Việt Nam.
    private let morning = ISO8601DateFormatter().date(from: "2026-12-16T01:30:00Z")!

    // MARK: Lời nhắn, ngày và múi giờ

    func testPromptUsesVietnamDateAndExactDataDirectory() throws {
        let dir = "/Users/a b/Tài liệu/ezviz monitor/data"
        let p = CodexPrompt.make(date: morning, dataDirectory: dir)
        XCTAssertTrue(p.hasPrefix("Phân tích EZVIZ ngày 16/12/2026 từ thư mục \(dir).\n\n"))
        XCTAssertTrue(p.contains("4. Loại trừ nhân viên, bao gồm người ngồi võng bên trái trong góc nhìn camera C6N."))
        XCTAssertTrue(p.contains("10. Không suy diễn số khách khi dữ liệu không đủ."))
        XCTAssertTrue(p.hasSuffix("Chỉ đọc và phân tích dữ liệu. Không sửa code, cấu hình, hình ảnh, video hoặc dữ liệu gốc."))
        for secret in ["appKey", "appSecret", ".env", "token", "TELEGRAM", "chat_id"] {
            XCTAssertFalse(p.contains(secret), secret)
        }
    }

    func testDateFollowsHoChiMinhTimeZone() throws {
        let f = ISO8601DateFormatter()
        // 23:59:59 ngày 16 ở Việt Nam là 16:59:59 UTC; 17:00 UTC đã sang ngày 17.
        XCTAssertEqual(CodexPrompt.displayDate(f.date(from: "2026-12-16T16:59:59Z")!), "16/12/2026")
        XCTAssertEqual(CodexPrompt.displayDate(f.date(from: "2026-12-16T17:00:00Z")!), "17/12/2026")
        // 00:30 sáng 16 ở Việt Nam vẫn là ngày 15 theo UTC.
        XCTAssertEqual(CodexPrompt.dayKey(f.date(from: "2026-12-15T17:30:00Z")!), "2026-12-16")
        XCTAssertEqual(CodexPrompt.displayDate(f.date(from: "2026-01-05T03:00:00Z")!), "05/01/2026")
    }

    // MARK: Tìm CLI

    func testExecutableDiscoveryOrder() {
        let home = "/Users/test"
        let all: Set<String> = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/Users/test/.local/bin/codex",
                                "/custom/bin/codex", CodexLocator.chatGPTBundled]
        func resolve(_ custom: String, _ available: Set<String>, path: String? = nil) -> String? {
            CodexLocator.resolve(customPath: custom, home: home, path: path, isExecutable: { available.contains($0) })
        }
        XCTAssertEqual(resolve("", all), CodexLocator.chatGPTBundled)
        XCTAssertEqual(resolve("", all.subtracting([CodexLocator.chatGPTBundled])), "/opt/homebrew/bin/codex")
        XCTAssertEqual(resolve("", ["/usr/local/bin/codex", "/Users/test/.local/bin/codex"]), "/usr/local/bin/codex")
        XCTAssertEqual(resolve("", ["/Users/test/.local/bin/codex"]), "/Users/test/.local/bin/codex")
        XCTAssertEqual(resolve("", ["/custom/bin/codex"], path: "/usr/bin:/custom/bin"), "/custom/bin/codex")
        XCTAssertNil(resolve("", []))
        // Đường dẫn tự đặt được ưu tiên, có mở rộng ~; đặt sai thì không âm thầm dùng chỗ khác.
        XCTAssertEqual(resolve("~/.local/bin/codex", all), "/Users/test/.local/bin/codex")
        XCTAssertEqual(resolve("  /custom/bin/codex ", all), "/custom/bin/codex")
        XCTAssertNil(resolve("/missing/codex", all))
    }

    // MARK: Thiếu cấu hình và kiểm tra trước khi gửi

    func testBlockedBeforeQueueing() async throws {
        let cli = try makeCLI()
        let home = try codexHome()
        let data = try dataDir()
        let svc = service(home: home)

        func blocked(_ s: CodexSettings, _ dir: URL = data, svc: CodexIntegrationService? = nil) async -> CodexSubmission {
            await (svc ?? self.service(home: home)).submit(s, dataDir: dir, now: morning)
        }

        var r = await blocked(settings(cli, enabled: false))
        XCTAssertEqual(r.status, .blocked)
        XCTAssertEqual(r.message, CodexError.disabled.errorDescription)

        r = await blocked(CodexSettings(enabled: true, executablePath: root.appending(path: "không có/codex").path,
                                        threadID: thread))
        XCTAssertTrue(r.message.hasPrefix("Không tìm thấy Codex CLI. Vui lòng kiểm tra cài đặt."))

        r = await blocked(settings(cli, thread: ""))
        XCTAssertEqual(r.message, CodexError.missingThread.errorDescription)
        r = await blocked(settings(cli, thread: "--resume"))
        XCTAssertEqual(r.message, CodexError.invalidThread.errorDescription)
        r = await blocked(settings(cli, thread: "99999999-0000-0000-0000-000000000000"))
        XCTAssertEqual(r.message, CodexError.threadNotFound.errorDescription)

        r = await blocked(settings(cli), root.appending(path: "không tồn tại"))
        XCTAssertEqual(r.message, CodexError.missingDataDirectory(root.appending(path: "không tồn tại").path).errorDescription)

        r = await blocked(settings(cli), try dataDir(events: nil), svc: svc)
        XCTAssertEqual(r.message, "Chưa có dữ liệu camera hôm nay để phân tích.")

        XCTAssertTrue(cli.queueCalls().isEmpty, "không được gọi codex queue khi kiểm tra thất bại")
    }

    func testNotLoggedInAndQueueUnsupported() async throws {
        let home = try codexHome()
        let data = try dataDir()
        let notLogged = try makeCLI(login: "Not logged in")
        var r = await service(home: home).submit(settings(notLogged), dataDir: data, now: morning)
        XCTAssertEqual(r.message, "Vui lòng đăng nhập Codex trước khi sử dụng.")
        XCTAssertTrue(notLogged.queueCalls().isEmpty)

        let old = try makeCLI(hasQueue: false)
        r = await service(home: home).submit(settings(old), dataDir: data, now: morning)
        XCTAssertEqual(r.message, CodexError.queueUnsupported.errorDescription)
        XCTAssertTrue(old.queueCalls().isEmpty)
    }

    func testArchivedThread() async throws {
        let cli = try makeCLI()
        let home = try codexHome(withThread: true, archived: true)
        let r = await service(home: home).submit(settings(cli), dataDir: try dataDir(), now: morning)
        XCTAssertEqual(r.message, CodexError.threadArchived.errorDescription)
    }

    func testThreadFoundBySessionIndexName() throws {
        let home = try codexHome(withThread: false)
        try Data(#"{"id":"abc","thread_name":"EZVIZ báo cáo","updated_at":"x"}"#.utf8)
            .write(to: home.appending(path: "session_index.jsonl"))
        XCTAssertEqual(CodexThreads.lookup("EZVIZ báo cáo", codexHome: home), .found)
        XCTAssertEqual(CodexThreads.lookup("abc", codexHome: home), .found)
        XCTAssertEqual(CodexThreads.lookup("khác", codexHome: home), .notFound)
    }

    func testTodayDataFromFiles() throws {
        let dir = root.appending(path: "data")
        let snaps = dir.appending(path: "snapshots/C6N")
        try FileManager.default.createDirectory(at: snaps, withIntermediateDirectories: true)
        XCTAssertFalse(TodayData.exists(in: dir, day: "2026-12-16"))
        try Data([1]).write(to: snaps.appending(path: "2026-12-15_07-00-00.jpg"))
        XCTAssertFalse(TodayData.exists(in: dir, day: "2026-12-16"))
        try Data([1]).write(to: snaps.appending(path: "2026-12-16_07-00-00.jpg"))
        XCTAssertTrue(TodayData.exists(in: dir, day: "2026-12-16"))

        let play = dir.appending(path: "playback/H3C/2026-12-17")
        try FileManager.default.createDirectory(at: play, withIntermediateDirectories: true)
        try Data([1]).write(to: play.appending(path: ".unfinished.mp4"))
        XCTAssertFalse(TodayData.exists(in: dir, day: "2026-12-17"))
        try Data([1]).write(to: play.appending(path: "H3C_20261217_060000-060500.mp4"))
        XCTAssertTrue(TodayData.exists(in: dir, day: "2026-12-17"))
    }

    // MARK: Gửi

    func testSuccessfulSubmissionPassesEachArgumentSeparately() async throws {
        let cli = try makeCLI()
        let home = try codexHome()
        let data = try dataDir()
        let r = await service(home: home).submit(settings(cli), dataDir: data, now: morning)
        XCTAssertEqual(r.status, .queued)
        XCTAssertEqual(r.message, "Đã gửi yêu cầu phân tích đến Codex.")
        XCTAssertEqual(r.day, "16/12/2026")
        XCTAssertNil(r.detail)

        let calls = cli.queueCalls()
        XCTAssertEqual(calls.count, 1)
        let args = try XCTUnwrap(calls.first)
        XCTAssertEqual(args, ["queue", "--thread", thread, "--message",
                              CodexPrompt.make(date: morning, dataDirectory: data.path), "--resume"])
        XCTAssertTrue(args[4].contains("Dữ liệu camera/data"))
    }

    func testResumeWarningWithExitZero() async throws {
        let cli = try makeCLI(queueStdout: "Queued message abc for thread \(thread)\n",
                              queueStderr: "\u{1B}[33mWarning: message was queued, but could not resume thread \(thread): daemon unavailable\u{1B}[0m\n")
        let r = await service(home: try codexHome()).submit(settings(cli), dataDir: try dataDir(), now: morning)
        XCTAssertEqual(r.status, .queuedResumeFailed)
        XCTAssertTrue(r.ok)
        XCTAssertNotEqual(r.message, CodexQueueOutcome.queuedMessage)
        let detail = try XCTUnwrap(r.detail)
        XCTAssertTrue(detail.hasPrefix("Warning: message was queued, but could not resume thread"))
        XCTAssertFalse(detail.contains("\u{1B}"))
    }

    func testFailedSubmission() async throws {
        let cli = try makeCLI(queueStdout: "",
                              queueStderr: "Error: failed to queue session message: thread/queue/add failed (code -32603) access_token=abcdef123456\n",
                              queueExit: 1)
        let r = await service(home: try codexHome()).submit(settings(cli), dataDir: try dataDir(), now: morning)
        XCTAssertEqual(r.status, .failed)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.message, "Không thể gửi yêu cầu đến Codex.")
        let detail = try XCTUnwrap(r.detail)
        XCTAssertTrue(detail.contains("failed to queue"))
        XCTAssertFalse(detail.contains("abcdef123456"))
    }

    func testClassifyOutputs() {
        XCTAssertEqual(CodexQueueOutcome.classify(CommandOutput(exitCode: 0, stdout: "Queued message 1 for thread t")).0, .queued)
        XCTAssertEqual(CodexQueueOutcome.classify(CommandOutput(exitCode: 0, stderr: "Error: failed to queue session message")).0, .failed)
        XCTAssertEqual(CodexQueueOutcome.classify(CommandOutput(exitCode: 0, stderr: "warning: resume failed")).0, .queuedResumeFailed)
        XCTAssertEqual(CodexQueueOutcome.classify(CommandOutput(exitCode: 2)).0, .failed)
        XCTAssertEqual(CodexQueueOutcome.classify(CommandOutput(exitCode: 0, timedOut: true)).0, .failed)
    }

    func testSanitize() {
        let s = CodexQueueOutcome.sanitize("\u{1B}[31mBearer abc.def token: xyz123 sk-abcdefghijkl\u{1B}[0m\n\n  done")
        XCTAssertEqual(s, "Bearer *** token: *** sk-*** done")
        XCTAssertEqual(CodexQueueOutcome.sanitize(String(repeating: "a", count: 400)).count, 301)
    }

    func testConnectionCheckSendsNothing() async throws {
        let cli = try makeCLI()
        let checks = await service(home: try codexHome()).testConnection(settings(cli))
        XCTAssertEqual(checks.map(\.ok), [true, true, true, true])
        XCTAssertTrue(checks[0].detail.contains("codex-cli 0.0.0-test"))
        XCTAssertTrue(cli.queueCalls().isEmpty)

        let bad = await service(home: try codexHome()).testConnection(settings(cli, thread: "khong-co"))
        XCTAssertEqual(bad.last?.ok, false)
    }

    func testTimeoutKillsCommand() async throws {
        let exe = root.appending(path: "slow")
        try "#!/bin/sh\nsleep 30\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let start = Date()
        let o = try await ProcessCommandRunner().run(exe.path, [], timeout: 0.5)
        XCTAssertTrue(o.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    // MARK: Chặn bấm trùng

    @MainActor
    func testDuplicateClickPrevention() async throws {
        let gate = SubmissionGate()
        var runs = 0
        var release: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            await gate.run {
                runs += 1
                await withCheckedContinuation { release = $0 }
                return "first"
            }
        }
        while release == nil { await Task.yield() }
        XCTAssertTrue(gate.busy)
        let second = await gate.run { runs += 1; return "second" }
        XCTAssertNil(second)
        release?.resume()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, "first")
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(gate.busy)
        let third = await gate.run { runs += 1; return "third" }
        XCTAssertEqual(third, "third")
    }

    // MARK: Cấu hình

    func testSettingsStoreHasNoDefaultThread() throws {
        let suite = "codex-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CodexSettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), CodexSettings())
        store.save(CodexSettings(enabled: true, executablePath: " /x/codex ", threadID: " t-1 \n"))
        XCTAssertEqual(store.load(), CodexSettings(enabled: true, executablePath: "/x/codex", threadID: "t-1"))
    }
}
