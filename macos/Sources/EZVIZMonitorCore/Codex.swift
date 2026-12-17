import Foundation

// Feature 004: gửi yêu cầu "Phân tích hôm nay" vào một thread Codex có sẵn bằng Codex CLI.
// Độc lập với backend Python và việc giám sát camera. Chỉ gửi lời nhắn và đường dẫn thư mục dữ liệu.

// MARK: - Cấu hình (UserDefaults trên máy, không có Thread ID mặc định)

public struct CodexSettings: Equatable, Sendable {
    public var enabled: Bool
    /// Đường dẫn Codex CLI người dùng tự đặt; trống = tự tìm.
    public var executablePath: String
    public var threadID: String

    public init(enabled: Bool = false, executablePath: String = "", threadID: String = "") {
        self.enabled = enabled
        self.executablePath = executablePath
        self.threadID = threadID
    }
}

public struct CodexSettingsStore {
    public enum Keys {
        public static let enabled = "codexEnabled"
        public static let executablePath = "codexExecutablePath"
        public static let threadID = "codexThreadID"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> CodexSettings {
        CodexSettings(enabled: defaults.bool(forKey: Keys.enabled),
                      executablePath: defaults.string(forKey: Keys.executablePath) ?? "",
                      threadID: defaults.string(forKey: Keys.threadID) ?? "")
    }

    public func save(_ s: CodexSettings) {
        defaults.set(s.enabled, forKey: Keys.enabled)
        defaults.set(s.executablePath.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.executablePath)
        defaults.set(s.threadID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.threadID)
    }
}

// MARK: - Tìm Codex CLI

public enum CodexLocator {
    public static let chatGPTBundled =
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

    /// Vị trí cài phổ biến theo thứ tự ưu tiên, rồi tới các thư mục trong PATH.
    public static func candidates(home: String, path: String?) -> [String] {
        var list = [chatGPTBundled, "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                    (home as NSString).appendingPathComponent(".local/bin/codex")]
        for dir in (path ?? "").split(separator: ":") where !dir.isEmpty {
            let p = (String(dir) as NSString).appendingPathComponent("codex")
            if !list.contains(p) { list.append(p) }
        }
        return list
    }

    public static func expand(_ path: String, home: String) -> String {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == "~" { return home }
        if p.hasPrefix("~/") { return (home as NSString).appendingPathComponent(String(p.dropFirst(2))) }
        return p
    }

    /// Đường dẫn tự đặt được ưu tiên; nếu đã đặt mà không chạy được thì trả nil (không âm thầm dùng chỗ khác).
    public static func resolve(customPath: String, home: String, path: String?,
                               isExecutable: (String) -> Bool) -> String? {
        let custom = expand(customPath, home: home)
        if !custom.isEmpty { return isExecutable(custom) ? custom : nil }
        return candidates(home: home, path: path).first(where: isExecutable)
    }

    public static func detect(home: String, path: String?, isExecutable: (String) -> Bool) -> String? {
        candidates(home: home, path: path).first(where: isExecutable)
    }
}

// MARK: - Lời nhắn

public enum CodexPrompt {
    public static let timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    /// `DD/MM/YYYY` theo giờ Việt Nam.
    public static func displayDate(_ date: Date) -> String { formatter("dd/MM/yyyy").string(from: date) }

    /// `YYYY-MM-DD` theo giờ Việt Nam, khớp trường `date` của events.jsonl và tên file.
    public static func dayKey(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }

    /// Chỉ gồm hướng dẫn phân tích, ngày và đường dẫn thư mục dữ liệu (FR-409).
    public static func make(date: Date, dataDirectory: String) -> String {
        """
        Phân tích EZVIZ ngày \(displayDate(date)) từ thư mục \(dataDirectory).

        Đọc README_for_ChatGPT.md, events.jsonl và toàn bộ snapshots, clips liên quan đến ngày được yêu cầu.

        Yêu cầu:
        1. Thống kê tổng lượt khách vào quán.
        2. Thống kê lượng khách theo từng giờ.
        3. Phân biệt khách ăn tại quán, khách ngồi ngoài vỉa hè và khách mua mang đi nếu đủ dữ liệu.
        4. Loại trừ nhân viên, bao gồm người ngồi võng bên trái trong góc nhìn camera C6N.
        5. Loại trừ người đi ngang qua và xe chạy ngoài đường.
        6. Đối chiếu hai camera để tránh đếm trùng.
        7. Xác định khung giờ đông khách nhất.
        8. Phân tích các hoạt động bất thường.
        9. Nêu rõ khoảng thời gian thiếu dữ liệu, độ tin cậy và các trường hợp không chắc chắn.
        10. Không suy diễn số khách khi dữ liệu không đủ.

        Trình bày báo cáo bằng tiếng Việt, có bảng thống kê và nhận xét.

        Chỉ đọc và phân tích dữ liệu. Không sửa code, cấu hình, hình ảnh, video hoặc dữ liệu gốc.
        """
    }
}

// MARK: - Chạy lệnh

public struct CommandOutput: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> CommandOutput
}

/// Chạy thẳng file thực thi bằng `Process`, mỗi đối số riêng biệt: không qua shell (FR-402).
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try Self.runBlocking(executable, arguments, timeout: timeout)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let closed = DispatchSemaphore(value: 0)
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        func close() { closed.signal() }
        func waitClosed(_ seconds: Double) { _ = closed.wait(timeout: .now() + seconds) }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    private static func attach(_ pipe: Pipe, to sink: Sink) {
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; sink.close() } else { sink.append(d) }
        }
    }

    static func runBlocking(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let outSink = Sink(), errSink = Sink()
        attach(out, to: outSink)
        attach(err, to: errSink)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 3) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        // Tiến trình con (ví dụ daemon do --resume khởi động) có thể giữ pipe mở: chỉ chờ EOF thêm một chút.
        outSink.waitClosed(1)
        errSink.waitClosed(1)
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        return CommandOutput(exitCode: process.terminationStatus, stdout: outSink.text, stderr: errSink.text,
                             timedOut: timedOut)
    }
}

// MARK: - Lỗi và kết quả

public enum CodexError: Error, Equatable, LocalizedError, Sendable {
    case disabled
    case missingCLI(customPath: String?)
    case queueUnsupported
    case notAuthenticated
    case missingThread
    case invalidThread
    case threadNotFound
    case threadArchived
    case missingDataDirectory(String)
    case noData
    case checkFailed(String)

    public var errorDescription: String? {
        switch self {
        case .disabled: return "Tích hợp Codex đang tắt. Bật trong Settings → Codex."
        case let .missingCLI(custom):
            if let custom, !custom.isEmpty {
                return "Không tìm thấy Codex CLI. Vui lòng kiểm tra cài đặt. (Đường dẫn đã đặt không chạy được: \(custom))"
            }
            return "Không tìm thấy Codex CLI. Vui lòng kiểm tra cài đặt."
        case .queueUnsupported: return "Codex CLI đang cài không có lệnh \"codex queue\". Hãy cập nhật Codex."
        case .notAuthenticated: return "Vui lòng đăng nhập Codex trước khi sử dụng."
        case .missingThread: return "Chưa nhập Codex Thread ID. Mở Settings → Codex để nhập."
        case .invalidThread: return "Codex Thread ID không hợp lệ. Kiểm tra lại trong Settings → Codex."
        case .threadNotFound: return "Không tìm thấy thread Codex với Thread ID đã nhập. Kiểm tra lại trong Settings → Codex."
        case .threadArchived: return "Thread Codex này đã được lưu trữ (archive). Bỏ lưu trữ trong Codex hoặc chọn thread khác."
        case let .missingDataDirectory(path): return "Không tìm thấy thư mục dữ liệu: \(path)"
        case .noData: return "Chưa có dữ liệu camera hôm nay để phân tích."
        case let .checkFailed(detail): return "Không kiểm tra được Codex CLI: \(detail)"
        }
    }
}

public enum CodexSubmissionStatus: String, Equatable, Sendable {
    /// Đã xếp lời nhắn vào thread.
    case queued
    /// Đã xếp lời nhắn nhưng CLI không resume được thread: cần mở Codex để chạy tiếp.
    case queuedResumeFailed
    /// Không xếp được lời nhắn.
    case failed
    /// Dừng ở bước kiểm tra, chưa gọi `codex queue`.
    case blocked
}

public struct CodexSubmission: Equatable, Sendable {
    public var status: CodexSubmissionStatus
    /// Ngày được phân tích, `DD/MM/YYYY`.
    public var day: String
    /// Thông báo ngắn cho người dùng.
    public var message: String
    /// Chi tiết đã làm sạch (cảnh báo hoặc lỗi của CLI).
    public var detail: String?

    public var ok: Bool { status == .queued || status == .queuedResumeFailed }

    public init(status: CodexSubmissionStatus, day: String, message: String, detail: String?) {
        self.status = status
        self.day = day
        self.message = message
        self.detail = detail
    }
}

public enum CodexQueueOutcome {
    public static let queuedMessage = "Đã gửi yêu cầu phân tích đến Codex."
    public static let resumeFailedMessage =
        "Đã xếp yêu cầu vào thread Codex nhưng Codex chưa tự chạy tiếp. Mở Codex và tiếp tục thread này để bắt đầu phân tích."
    public static let failedMessage = "Không thể gửi yêu cầu đến Codex."

    /// Đọc cả stdout lẫn stderr, kể cả khi mã thoát là 0 (FR-406).
    public static func classify(_ o: CommandOutput) -> (CodexSubmissionStatus, String?) {
        let all = [o.stdout, o.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let lower = all.lowercased()
        if o.timedOut { return (.failed, "Codex CLI không phản hồi trong thời gian chờ") }
        if o.exitCode != 0 || lower.contains("failed to queue") {
            return (.failed, sanitize(all.isEmpty ? "mã thoát \(o.exitCode)" : all))
        }
        let resumeWarning = lower.contains("could not resume") || lower.contains("failed to resume")
            || lower.contains("unable to resume")
            || lower.split(separator: "\n").contains { $0.contains("warning") && $0.contains("resume") }
        if resumeWarning {
            let line = all.split(separator: "\n").first { $0.lowercased().contains("resume") }.map(String.init) ?? all
            return (.queuedResumeFailed, sanitize(line))
        }
        return (.queued, nil)
    }

    /// Bỏ mã màu, che token, gom khoảng trắng, rút gọn (FR-410).
    public static func sanitize(_ text: String, limit: Int = 300) -> String {
        var s = text
        let rules: [(String, String)] = [
            ("\u{1B}\\[[0-9;?]*[A-Za-z]", ""),
            ("(?i)bearer\\s+[A-Za-z0-9._~+/=-]+", "Bearer ***"),
            ("(?i)((?:access_?|refresh_?|id_?)?token|api[_-]?key|secret|password)([\"']?\\s*[=:]\\s*[\"']?)[^\\s\"'&]+", "$1$2***"),
            ("sk-[A-Za-z0-9_-]{8,}", "sk-***"),
            ("eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+", "***"),
            ("\\s+", " "),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > limit { s = String(s.prefix(limit)) + "…" }
        return s
    }
}

// MARK: - Thread và dữ liệu hôm nay

public enum CodexThreadLookup: Equatable, Sendable { case found, archived, notFound }

public enum CodexThreads {
    public static func isValidID(_ id: String) -> Bool {
        let t = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.count <= 200 && t == id && !t.contains(where: { $0.isNewline }) && !t.hasPrefix("-")
    }

    /// Chỉ xem tên file và `id`/`thread_name` trong `session_index.jsonl`; không đọc nội dung thread.
    public static func lookup(_ thread: String, codexHome: URL) -> CodexThreadLookup {
        let fm = FileManager.default
        func hasRollout(in dir: URL) -> Bool {
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil,
                                        options: [.skipsHiddenFiles]) else { return false }
            for case let url as URL in e where url.lastPathComponent.hasSuffix("-\(thread).jsonl") { return true }
            return false
        }
        if hasRollout(in: codexHome.appending(path: "sessions")) { return .found }
        if hasRollout(in: codexHome.appending(path: "archived_sessions")) { return .archived }
        let index = codexHome.appending(path: "session_index.jsonl")
        if let data = try? Data(contentsOf: index) {
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if obj["id"] as? String == thread || obj["thread_name"] as? String == thread { return .found }
            }
        }
        return .notFound
    }
}

public enum TodayData {
    /// Có dòng `events.jsonl`, ảnh, clip hoặc video tải về của ngày `day` (`YYYY-MM-DD`) không.
    public static func exists(in dataDir: URL, day: String) -> Bool {
        let fm = FileManager.default
        let events = dataDir.appending(path: "events.jsonl")
        if let data = try? Data(contentsOf: events, options: .mappedIfSafe) {
            for needle in ["\"date\": \"\(day)\"", "\"date\":\"\(day)\""]
            where data.range(of: Data(needle.utf8)) != nil { return true }
        }
        for kind in ["snapshots", "clips"] {
            let root = dataDir.appending(path: kind)
            for cam in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !cam.hasPrefix(".") {
                let files = (try? fm.contentsOfDirectory(atPath: root.appending(path: cam).path)) ?? []
                if files.contains(where: { $0.hasPrefix("\(day)_") && !$0.hasSuffix(".part") }) { return true }
            }
        }
        let playback = dataDir.appending(path: "playback")
        for cam in (try? fm.contentsOfDirectory(atPath: playback.path)) ?? [] where !cam.hasPrefix(".") {
            let files = (try? fm.contentsOfDirectory(atPath: playback.appending(path: cam).appending(path: day).path)) ?? []
            if files.contains(where: { $0.hasSuffix(".mp4") && !$0.hasPrefix(".") }) { return true }
        }
        return false
    }
}

// MARK: - Dịch vụ

public struct CodexCheck: Equatable, Identifiable, Sendable {
    public var id: String { title }
    public var title: String
    public var ok: Bool
    public var detail: String
}

public struct CodexIntegrationService: Sendable {
    public static let checkTimeout: TimeInterval = 20
    public static let queueTimeout: TimeInterval = 90

    public let runner: CommandRunning
    public let home: String
    public let pathEnv: String?
    public let codexHome: URL
    private let isExecutable: @Sendable (String) -> Bool

    public init(runner: CommandRunning = ProcessCommandRunner(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.runner = runner
        self.home = home
        self.pathEnv = environment["PATH"]
        if let ch = environment["CODEX_HOME"], !ch.isEmpty {
            codexHome = URL(fileURLWithPath: CodexLocator.expand(ch, home: home))
        } else {
            codexHome = URL(fileURLWithPath: home).appending(path: ".codex")
        }
        self.isExecutable = isExecutable
    }

    public func resolveExecutable(_ s: CodexSettings) -> String? {
        CodexLocator.resolve(customPath: s.executablePath, home: home, path: pathEnv, isExecutable: isExecutable)
    }

    public func detectExecutable() -> String? {
        CodexLocator.detect(home: home, path: pathEnv, isExecutable: isExecutable)
    }

    // Các bước kiểm tra không gửi gì vào Codex.

    func checkQueueSupport(_ exe: String) async throws {
        let o: CommandOutput
        do { o = try await runner.run(exe, ["queue", "--help"], timeout: Self.checkTimeout) }
        catch { throw CodexError.missingCLI(customPath: nil) }
        let text = o.stdout + o.stderr
        guard o.exitCode == 0, text.contains("--thread"), text.contains("--message") else {
            throw CodexError.queueUnsupported
        }
    }

    /// `codex login status` thoát với mã 0 cả khi chưa đăng nhập: phải đọc nội dung.
    func checkLogin(_ exe: String) async throws {
        let o: CommandOutput
        do { o = try await runner.run(exe, ["login", "status"], timeout: Self.checkTimeout) }
        catch { throw CodexError.checkFailed(CodexQueueOutcome.sanitize(error.localizedDescription)) }
        let text = (o.stdout + "\n" + o.stderr).lowercased()
        if o.timedOut { throw CodexError.checkFailed("lệnh login status không phản hồi") }
        if text.contains("not logged in") || !text.contains("logged in") { throw CodexError.notAuthenticated }
    }

    func checkThread(_ thread: String) throws {
        if thread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw CodexError.missingThread }
        guard CodexThreads.isValidID(thread) else { throw CodexError.invalidThread }
        switch CodexThreads.lookup(thread, codexHome: codexHome) {
        case .found: return
        case .archived: throw CodexError.threadArchived
        case .notFound: throw CodexError.threadNotFound
        }
    }

    /// Kiểm tra theo đúng thứ tự FR-405. Trả về đường dẫn CLI nếu mọi bước đạt.
    public func preflight(_ s: CodexSettings, dataDir: URL, now: Date) async throws -> String {
        guard s.enabled else { throw CodexError.disabled }
        guard let exe = resolveExecutable(s) else {
            throw CodexError.missingCLI(customPath: s.executablePath.isEmpty ? nil : s.executablePath)
        }
        try await checkQueueSupport(exe)
        try await checkLogin(exe)
        try checkThread(s.threadID)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dataDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw CodexError.missingDataDirectory(dataDir.path)
        }
        guard TodayData.exists(in: dataDir, day: CodexPrompt.dayKey(now)) else { throw CodexError.noData }
        return exe
    }

    public func queueArguments(thread: String, message: String) -> [String] {
        ["queue", "--thread", thread, "--message", message, "--resume"]
    }

    /// Kiểm tra rồi gửi. Không bao giờ ném lỗi: mọi trường hợp được trả về dạng `CodexSubmission`.
    public func submit(_ s: CodexSettings, dataDir: URL, now: Date = Date()) async -> CodexSubmission {
        let day = CodexPrompt.displayDate(now)
        let exe: String
        do {
            exe = try await preflight(s, dataDir: dataDir, now: now)
        } catch let e as CodexError {
            return CodexSubmission(status: .blocked, day: day, message: e.errorDescription ?? "Lỗi", detail: nil)
        } catch {
            return CodexSubmission(status: .blocked, day: day, message: CodexQueueOutcome.failedMessage,
                                   detail: CodexQueueOutcome.sanitize(error.localizedDescription))
        }
        let prompt = CodexPrompt.make(date: now, dataDirectory: dataDir.path)
        let output: CommandOutput
        do {
            output = try await runner.run(exe, queueArguments(thread: s.threadID, message: prompt),
                                          timeout: Self.queueTimeout)
        } catch {
            return CodexSubmission(status: .failed, day: day, message: CodexQueueOutcome.failedMessage,
                                   detail: CodexQueueOutcome.sanitize(error.localizedDescription))
        }
        let (status, detail) = CodexQueueOutcome.classify(output)
        switch status {
        case .queued:
            return CodexSubmission(status: .queued, day: day, message: CodexQueueOutcome.queuedMessage, detail: nil)
        case .queuedResumeFailed:
            return CodexSubmission(status: .queuedResumeFailed, day: day,
                                   message: CodexQueueOutcome.resumeFailedMessage, detail: detail)
        default:
            return CodexSubmission(status: .failed, day: day, message: CodexQueueOutcome.failedMessage, detail: detail)
        }
    }

    /// Kiểm tra kết nối cho Settings: không gửi tin nào vào Codex.
    public func testConnection(_ s: CodexSettings) async -> [CodexCheck] {
        var checks: [CodexCheck] = []
        guard let exe = resolveExecutable(s) else {
            let e = CodexError.missingCLI(customPath: s.executablePath.isEmpty ? nil : s.executablePath)
            return [CodexCheck(title: "Codex CLI", ok: false, detail: e.errorDescription ?? "")]
        }
        let version = (try? await runner.run(exe, ["--version"], timeout: Self.checkTimeout))
            .map { CodexQueueOutcome.sanitize($0.stdout.isEmpty ? $0.stderr : $0.stdout, limit: 80) } ?? ""
        checks.append(CodexCheck(title: "Codex CLI", ok: true, detail: version.isEmpty ? exe : "\(version) · \(exe)"))
        func record(_ title: String, _ okDetail: String, _ body: () async throws -> Void) async {
            do { try await body(); checks.append(CodexCheck(title: title, ok: true, detail: okDetail)) }
            catch let e as CodexError { checks.append(CodexCheck(title: title, ok: false, detail: e.errorDescription ?? "")) }
            catch { checks.append(CodexCheck(title: title, ok: false, detail: CodexQueueOutcome.sanitize(error.localizedDescription))) }
        }
        await record("Lệnh codex queue", "Có hỗ trợ") { try await checkQueueSupport(exe) }
        await record("Đăng nhập", "Đã đăng nhập") { try await checkLogin(exe) }
        await record("Thread", "Tìm thấy thread trong Codex") { try checkThread(s.threadID) }
        return checks
    }
}

// MARK: - Chặn bấm trùng

@MainActor
public final class SubmissionGate {
    public private(set) var busy = false

    public init() {}

    /// Chạy `operation` nếu chưa có lần gửi nào đang chạy; ngược lại trả về nil ngay, không chạy gì.
    public func run<T>(_ operation: () async -> T) async -> T? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        return await operation()
    }
}
