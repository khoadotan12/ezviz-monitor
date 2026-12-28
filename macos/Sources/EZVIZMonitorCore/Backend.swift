import Foundation

/// Tìm Python và dựng môi trường chạy backend. Không ghép chuỗi lệnh shell: luôn dùng mảng tham số.
public enum BackendRuntime {
    /// File chạy cùng các tham số đứng trước lệnh.
    public struct Launcher: Equatable, Sendable {
        public let executable: URL
        public let prefix: [String]
        public static func python(_ url: URL) -> Launcher { .init(executable: url, prefix: ["-m", "ezviz_monitor"]) }
    }

    /// App đóng gói có backend nào thì dùng backend đó. App kèm Python đổi được bằng khoá ẩn (100 T045):
    /// biến môi trường `EZVIZ_MONITOR_BACKEND` hoặc UserDefaults `backend` là "swift" hay "python".
    static func usesSwift(environment: [String: String] = ProcessInfo.processInfo.environment,
                          stored: String? = UserDefaults.standard.string(forKey: "backend"),
                          swiftOnly: Bool = Bundle.main.url(forAuxiliaryExecutable: "ezviz-backend") != nil && !isBundled) -> Bool {
        swiftOnly || (environment["EZVIZ_MONITOR_BACKEND"] ?? stored) == "swift"
    }

    public static func launcher(workspace: URL) throws -> Launcher {
        if usesSwift() {
            guard let url = Bundle.main.url(forAuxiliaryExecutable: "ezviz-backend"), FileManager.default.isExecutableFile(atPath: url.path) else {
                throw BackendError.failed("App này không kèm backend Swift. Hãy cài lại app.")
            }
            return Launcher(executable: url, prefix: [])
        }
        guard let python = python(workspace: workspace) else { throw BackendError.noPython(workspace) }
        return .python(python)
    }

    /// Python đóng gói trong app (Contents/Resources/backend/python), nếu không có thì `.venv` của workspace.
    public static func python(workspace: URL) -> URL? {
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("backend/python/bin/python3")
            if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        }
        if let override = ProcessInfo.processInfo.environment["EZVIZ_MONITOR_PYTHON"],
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        let venv = workspace.appendingPathComponent(".venv/bin/python")
        return FileManager.default.isExecutableFile(atPath: venv.path) ? venv : nil
    }

    public static var isBundled: Bool {
        guard let res = Bundle.main.resourceURL else { return false }
        return FileManager.default.isExecutableFile(atPath: res.appendingPathComponent("backend/python/bin/python3").path)
    }

    public static func environment(workspace: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["EZVIZ_MONITOR_PROJECT_DIR"] = workspace.path
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        if isBundled {
            env["PYTHONNOUSERSITE"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"   // không ghi .pyc vào bundle đã ký
            env.removeValue(forKey: "PYTHONPATH")
            env.removeValue(forKey: "PYTHONHOME")
        }
        let path = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + path
        return env
    }
}

public enum BackendError: LocalizedError {
    case noWorkspace
    case noPython(URL)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noWorkspace:
            return "Chưa chọn thư mục dự án (nơi có config.toml và .env)."
        case let .noPython(ws):
            return "Không tìm thấy Python để chạy backend. Hãy dùng bản app đã đóng gói, hoặc chạy `uv sync` trong \(ws.path)."
        case let .failed(msg):
            return msg
        }
    }
}

/// Chạy một lệnh `ezviz-monitor` ngắn và đọc JSON ở stdout (Settings, status, test-connection, migrate).
public enum OneShot {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: String
    }

    public static func run(_ args: [String], workspace: URL, input: Data? = nil, timeout: TimeInterval = 60,
                           python: URL? = nil) async throws -> Output {
        let launcher = try python.map(BackendRuntime.Launcher.python) ?? BackendRuntime.launcher(workspace: workspace)
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = launcher.executable
                proc.arguments = launcher.prefix + args
                proc.environment = BackendRuntime.environment(workspace: workspace)
                proc.currentDirectoryURL = workspace
                let out = Pipe(), err = Pipe(), inp = Pipe()
                proc.standardOutput = out
                proc.standardError = err
                proc.standardInput = inp
                do { try proc.run() } catch {
                    cont.resume(throwing: BackendError.failed("Không chạy được backend: \(error.localizedDescription)"))
                    return
                }
                if let input { inp.fileHandleForWriting.write(input) }
                try? inp.fileHandleForWriting.close()
                let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                var stdoutData = Data(), stderrData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async { stdoutData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter()
                DispatchQueue.global().async { stderrData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                proc.waitUntilExit()
                group.wait()
                timer.cancel()
                cont.resume(returning: Output(status: proc.terminationStatus, stdout: stdoutData,
                                              stderr: String(decoding: stderrData, as: UTF8.self)))
            }
        }
    }

    public static func json<T: Decodable>(_ type: T.Type, _ args: [String], workspace: URL, input: Data? = nil,
                                          python: URL? = nil) async throws -> T {
        let out = try await run(args, workspace: workspace, input: input, python: python)
        do {
            return try JSONCoding.decoder().decode(T.self, from: out.stdout)
        } catch {
            let reason = out.stderr.split(separator: "\n").last.map(String.init) ?? "mã thoát \(out.status)"
            throw BackendError.failed(reason.trimmingCharacters(in: .whitespaces))
        }
    }
}

/// Tiến trình `ezviz-monitor serve` do app sở hữu (FR-102–FR-105).
public final class BackendProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = LineBuffer()
    private var stderrTail: [String] = []

    public var onMessage: (@Sendable (BackendMessage) -> Void)?
    /// Gọi khi tiến trình kết thúc: mã thoát và vài dòng stderr cuối.
    public var onExit: (@Sendable (Int32, [String]) -> Void)?

    public var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }
    public var pid: Int32? { lock.withLock { process?.isRunning == true ? process?.processIdentifier : nil } }

    public init() {}

    public func start(workspace: URL, python: URL? = nil, playback: PlaybackRequest? = nil) throws {
        guard !isRunning else { return }
        let launcher = try python.map(BackendRuntime.Launcher.python) ?? BackendRuntime.launcher(workspace: workspace)
        let proc = Process()
        proc.executableURL = launcher.executable
        proc.arguments = playback?.arguments(launcher) ?? launcher.prefix + ["serve"]
        proc.environment = BackendRuntime.environment(workspace: workspace)
        proc.currentDirectoryURL = workspace
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        lock.withLock {
            buffer = LineBuffer()
            stderrTail = []
        }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            let lines = self.lock.withLock { self.buffer.append(chunk) }
            for line in lines {
                if let msg = try? BackendMessage.decode(line) { self.onMessage?(msg) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: chunk, as: UTF8.self)
            self.lock.withLock {
                self.stderrTail.append(contentsOf: text.split(separator: "\n").map(String.init))
                if self.stderrTail.count > 40 { self.stderrTail.removeFirst(self.stderrTail.count - 40) }
            }
        }
        proc.terminationHandler = { [weak self] p in
            guard let self else { return }
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            // Đọc nốt phần còn lại trong pipe (ví dụ message `stopped`).
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            let lines = self.lock.withLock { self.buffer.append(rest) }
            for line in lines { if let msg = try? BackendMessage.decode(line) { self.onMessage?(msg) } }
            let tail = self.lock.withLock { () -> [String] in
                self.process = nil
                self.stdin = nil
                return self.stderrTail
            }
            self.onExit?(p.terminationStatus, tail)
        }
        try proc.run()
        lock.withLock {
            process = proc
            stdin = inPipe.fileHandleForWriting
        }
    }

    public func send(_ command: BackendCommand) {
        let handle = lock.withLock { stdin }
        do { try handle?.write(contentsOf: command.line()) } catch {}
    }

    /// Dừng êm: lệnh `shutdown` + đóng stdin; quá hạn thì SIGTERM rồi SIGKILL. Trả về khi tiến trình đã thoát.
    public func stop(timeout: TimeInterval = 8) async {
        let (proc, handle) = lock.withLock { (process, stdin) }
        guard let proc, proc.isRunning else { return }
        do { try handle?.write(contentsOf: BackendCommand.shutdown.line()) } catch {}
        try? handle?.close()
        if await Self.wait(proc, seconds: timeout) { return }
        proc.terminate()
        if await Self.wait(proc, seconds: 3) { return }
        kill(proc.processIdentifier, SIGKILL)
        _ = await Self.wait(proc, seconds: 2)
    }

    /// Dừng ngay lập tức, đồng bộ (dùng khi app buộc phải thoát).
    public func killNow() {
        guard let proc = lock.withLock({ process }), proc.isRunning else { return }
        try? lock.withLock { stdin }?.close()
        proc.terminate()
        let deadline = Date().addingTimeInterval(2)
        while proc.isRunning && Date() < deadline { usleep(50_000) }
        if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
    }

    private static func wait(_ proc: Process, seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !proc.isRunning
    }
}
