import Foundation

public enum ExitCode {
    public static let ok: Int32 = 0, error: Int32 = 1, config: Int32 = 2, locked: Int32 = 4
}

/// Version lấy từ Info.plist của app chứa file chạy này; chạy từ mã nguồn thì là "dev".
public enum BackendVersion {
    public static let current: String = {
        var dir = Paths.resolve(CommandLine.arguments[0])
        while dir != "/" {
            dir = (dir as NSString).deletingLastPathComponent
            if let info = NSDictionary(contentsOfFile: dir + "/Contents/Info.plist"), let v = info["CFBundleShortVersionString"] as? String { return v }
        }
        return "dev"
    }()
}

/// Hàng đợi lệnh từ app; `next` chờ tới khi có lệnh hoặc hết giờ.
final class CommandQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var items: [Record] = []

    func push(_ command: Record) {
        lock.withLock { items.append(command) }
        ready.signal()
    }

    func next(within seconds: TimeInterval) async -> Record? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                _ = self.ready.wait(timeout: .now() + seconds)
                done.resume(returning: self.lock.withLock { self.items.isEmpty ? nil : self.items.removeFirst() })
            }
        }
    }
}

/// `serve`: giám sát như tiến trình con của app (002 contracts/ipc.md). `send` nhận từng message JSON.
public final class Server: @unchecked Sendable {
    private static let log = Log("serve")
    private static let stateEvery: TimeInterval = 5
    private static let storageEvery: TimeInterval = 60
    /// Thời gian chờ việc đang chạy dở trước khi huỷ lời gọi mạng.
    private static let grace: TimeInterval = 3

    private let paths: Paths
    private var options: Monitor.Options
    private let output: (Data) -> Void
    private let outputLock = NSLock()
    private let commands = CommandQueue()
    private let lock = NSLock()
    private var stopping = false
    private var work: Task<Int32, Never>?
    private var startedAt: Date?
    private var storage: (at: TimeInterval, bytes: Int)?

    public convenience init(paths: Paths, output: @escaping (Data) -> Void) { self.init(paths: paths, options: .init(), output: output) }

    init(paths: Paths, options: Monitor.Options, output: @escaping (Data) -> Void) {
        self.paths = paths
        self.options = options
        self.output = output
    }

    private func send(_ message: Record) {
        let data = JSONValue.object(message).data() + Data("\n".utf8)
        outputLock.withLock { output(data) }
    }

    // MARK: đầu vào từ app, tín hiệu dừng

    /// Một dòng lệnh từ app; nil là app đã đóng stdin.
    public func receive(_ line: String?) {
        guard let line else {
            commands.push(["cmd": .string("__eof__")])
            cancelSoon()
            return
        }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let value = try? JSONValue.parse(Data(text.utf8)) else {
            commands.push(["cmd": .string("__invalid__")])
            return
        }
        guard let command = value.object else { return }
        commands.push(command)
        if command.text("cmd") == "shutdown" { cancelSoon() }
    }

    /// SIGTERM hoặc mất tiến trình cha.
    public func stop() {
        lock.withLock { stopping = true }
        commands.push(["cmd": .string("__wake__")])
        cancelSoon()
    }

    /// App chỉ chờ vài giây: việc đang chờ mạng quá lâu thì huỷ, lần chạy sau lấy lại.
    private func cancelSoon() {
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.grace) { [weak self] in self?.lock.withLock { self?.work }?.cancel() }
    }

    // MARK: vòng đời

    public func run(tick: TimeInterval = 1) async -> Int32 {
        let task = Task { await self.main(tick) }
        lock.withLock { work = task }
        return await task.value
    }

    private func main(_ tick: TimeInterval) async -> Int32 {
        let monitorLock: MonitorLock
        do { monitorLock = try MonitorLock(path: paths.lock) } catch let held as MonitorLock.Held {
            let pid = held.pid.map(String.init) ?? "None"
            send(["type": .string("fatal"), "code": .string("locked"), "pid": .opt(held.pid),
                  "message": .string("Đã có một tiến trình giám sát khác đang chạy (pid \(pid)). Có thể là LaunchAgent cũ: dùng Chuyển đổi trong app.")])
            return ExitCode.locked
        } catch { return fatal("error", error, ExitCode.error) }
        defer {
            monitorLock.release()
            send(["type": .string("stopped")])
        }
        var migrated: [String] = []
        let monitor: Monitor
        do {
            let state = try StateStore(path: paths.stateDB, today: options.clock.today)
            do { migrated = try SettingsWriter.migrate(project: paths.project, state: state, now: options.clock.now()) } catch {
                migrated = ["lỗi: \(error)"]
            }
            state.close()
            let changed = options.playback.changed
            options.playback.changed = { [weak self] camera, day in
                changed(camera, day)
                self?.send(["type": .string("playback_saved"), "camera": .string(camera), "date": .string(day)])
            }
            monitor = try Monitor(paths: paths, options: options)
        } catch let error as ConfigError { return fatal("config", error, ExitCode.config) } catch { return fatal("error", error, ExitCode.error) }
        defer { monitor.c.state.close() }

        startedAt = options.clock.now()
        send(["type": .string("hello"), "version": .string(BackendVersion.current), "pid": .int(Int(getpid())), "project": .string(paths.project)])
        Self.log.info("Bắt đầu giám sát \(monitor.c.config.enabledCameras.count) camera")
        if !migrated.isEmpty { Self.log.info("Cập nhật config.toml cho bản mới: \(migrated.joined(separator: "; "))") }
        do {
            try monitor.scheduler.heartbeat()
            try monitor.writeReadme()
            try monitor.c.dispatcher.purgeLegacyDetection()
            try monitor.registerJobs()
        } catch { return fatal("error", error, ExitCode.error) }
        sendState(monitor)
        do { try await monitor.alarms.catchUp() } catch {
            if !Task.isCancelled { Self.log.warning("Bắt kịp sự kiện lỗi: \(error); sẽ thử lại ở chu kỳ sau") }
        }
        var lastState = -Self.stateEvery
        while !lock.withLock({ stopping }) {
            if let command = await commands.next(within: tick) {
                await handle(command, monitor)
                continue
            }
            await monitor.scheduler.tick()
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastState >= Self.stateEvery {
                sendState(monitor)
                lastState = now
            }
        }
        await monitor.stop()
        Self.log.info("Đã dừng giám sát")
        return ExitCode.ok
    }

    private func fatal(_ code: String, _ error: Error, _ exit: Int32) -> Int32 {
        send(["type": .string("fatal"), "code": .string(code), "message": .string(Redactor.redact("\(error)"))])
        return exit
    }

    private func sendState(_ monitor: Monitor) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if storage.map({ uptime - $0.at >= Self.storageEvery }) ?? true {
            storage = (uptime, DataFolder(monitor.c.config.dataDir).storageBytes())
        }
        let live = StatusBuilder.Live(startedAt: startedAt, nextCapture: monitor.snapshots.nextCapture,
                                      cleanupPrompt: monitor.cleanup.prompt?.payload ?? .null, storageBytes: storage?.bytes,
                                      playback: monitor.auto.live(), savedAt: monitor.auto.savedAt)
        do {
            var state = try StatusBuilder(config: monitor.c.config, state: monitor.c.state, now: options.clock.now(), live: live).snapshot()
            state["type"] = .string("state")
            send(state)
        } catch { Self.log.error("Không dựng được trạng thái cho app: \(error)") }
    }

    // MARK: lệnh

    private func handle(_ command: Record, _ monitor: Monitor) async {
        let name = command.text("cmd") ?? ""
        func reply(_ data: JSONValue = .null, error: String? = nil) {
            guard let id = command["id"], id != .null else { return }
            var message: Record = ["type": .string("result"), "id": id, "ok": .bool(error == nil)]
            if let error { message["error"] = .string(Redactor.redact(error)) } else { message["data"] = data }
            send(message)
        }
        switch name {
        case "__eof__", "shutdown":
            Self.log.info(name == "shutdown" ? "Nhận lệnh dừng từ app" : "App đã đóng kết nối; dừng giám sát")
            lock.withLock { stopping = true }
            reply()
            return
        case "__wake__": return
        case "refresh":
            sendState(monitor)
            reply()
            return
        case "capture_now":
            let camera: Camera
            do { camera = try monitor.c.config.camera(named: command.text("camera") ?? "") } catch { return reply(error: "\(error)") }
            do {
                let record = try await monitor.snapshots.capture(camera, source: "manual")
                reply(.object(["image": record["image"] ?? .null, "timestamp": record["timestamp"] ?? .null]))
            } catch {
                Self.log.warning("\(camera.name): chụp ngay không được — \(error)")
                reply(error: "\(error)")
            }
        case "cleanup":
            do {
                reply(.object(["deleted": .int(try monitor.cleanup.answer(command.text("prompt") ?? "", confirm: command["confirm"] == .bool(true)))]))
            } catch {
                Self.log.warning("Không dọn được dữ liệu cũ: \(error)")
                reply(error: "\(error)")
            }
        case "closed_days":
            do {
                let changed = try monitor.closed.change(command["days"], closed: command["closed"])
                if !changed.isEmpty {
                    try monitor.daily.closedChanged(changed)
                    try monitor.writeReadme()
                }
                reply(.object(["changed": .strings(changed)]))
            } catch {
                Self.log.warning("Không đổi được ngày nghỉ: \(error)")
                reply(error: "\(error)")
            }
        case "__invalid__":
            Self.log.warning("Bỏ qua lệnh không phải JSON từ app")
            return
        default:
            return reply(error: "lệnh không hỗ trợ: \(name)")
        }
        sendState(monitor)
    }
}

/// Chạy `serve` với stdin, stdout, tín hiệu và file log thật.
public enum ServeProcess {
    private static let categories = [
        ("snapshot", "snapshot"), ("playback", "playback"), ("closed_days", "lifecycle"), ("retention", "storage"),
        ("monitor.health", "camera"), ("monitor.alarms", "alarm"), ("ezviz", "api"), ("notify", "notify"), ("serve", "lifecycle"),
    ]
    static func category(_ logger: String) -> String {
        categories.first { logger.hasPrefix("ezviz_monitor." + $0.0) }?.1 ?? "system"
    }

    static func activity(_ e: Log.Entry) -> Record {
        ["type": .string("activity"), "ts": .string(ShopTime.iso(e.date)), "level": .string(e.level.rawValue.lowercased()),
         "category": .string(category(e.name)), "message": .string(e.message)]
    }

    public static func run(paths: Paths) async -> Int32 {
        signal(SIGPIPE, SIG_IGN)  // mất app thì ghi stdout chỉ báo lỗi, không giết tiến trình
        let lock = NSLock()
        let write: (Data) -> Void = { data in lock.withLock { try? FileHandle.standardOutput.write(contentsOf: data) } }
        let file = try? LogFile(directory: paths.logDir)
        _ = Log.addSink { entry in
            file?.write(entry)
            if let line = file?.line(entry) { try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8)) }
            write(JSONValue.object(activity(entry)).data() + Data("\n".utf8))
        }
        let server = Server(paths: paths, output: write)

        var sources: [DispatchSourceProtocol] = []
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { server.stop() }
            source.resume()
            sources.append(source)
        }
        let parent = getppid(), timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler {
            guard getppid() != parent else { return }
            timer.cancel()
            Log("serve").info("App đã thoát; dừng giám sát")
            server.stop()
        }
        timer.resume()
        sources.append(timer)
        Thread.detachNewThread {
            while let line = readLine() { server.receive(line) }
            server.receive(nil)
        }
        let code = await server.run()
        sources.forEach { $0.cancel() }
        return code
    }
}
