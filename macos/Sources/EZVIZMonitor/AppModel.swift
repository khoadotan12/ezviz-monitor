import AppKit
import Foundation
import Observation
import ServiceManagement
import EZVIZMonitorCore

enum MonitorStatus: Equatable {
    case stopped, starting, running, stopping
    case error(String)

    var title: String {
        switch self {
        case .stopped: return "Đã dừng"
        case .starting: return "Đang khởi động"
        case .running: return "Đang chạy"
        case .stopping: return "Đang dừng"
        case .error: return "Lỗi"
        }
    }

    var isActive: Bool { self == .starting || self == .running }
}

@MainActor
@Observable
final class AppModel {
    // MARK: Trạng thái hiển thị
    var status: MonitorStatus = .stopped
    var state: MonitorState?
    let playback = PlaybackModel()
    var activity: [ActivityEntry] = []
    var settings: SettingsInfo?
    var settingsError: String?
    var launchAgent: LaunchAgentStatus?
    var banner: String?
    var captureInFlight: Set<String> = []
    /// Kết quả Chụp ngay gần nhất của từng camera, hiện ngay trên thẻ camera.
    var captureNotes: [String: (ok: Bool, text: String)] = [:]
    var workspace: URL?
    /// Cấu hình Codex (feature 004), lưu trong UserDefaults của máy này.
    var codexSettings: CodexSettings = CodexSettingsStore().load() {
        didSet { CodexSettingsStore().save(codexSettings) }
    }
    var codexInFlight = false
    /// Kết quả lần gửi "Phân tích hôm nay" gần nhất, hiện thành banner.
    var codexResult: CodexSubmission?
    var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status

    var startOnLaunch: Bool {
        didSet { UserDefaults.standard.set(startOnLaunch, forKey: Keys.startOnLaunch) }
    }

    private enum Keys {
        static let workspace = "workspacePath"
        static let startOnLaunch = "startMonitoringOnLaunch"
    }

    private let backend = BackendProcess()
    private let codexGate = SubmissionGate()
    let codexService = CodexIntegrationService()
    private var userStopped = false
    private var pending: [String: CheckedContinuation<(Bool, String?), Never>] = [:]
    private var refreshTimer: Timer?
    static let maxActivity = 2000

    init() {
        startOnLaunch = UserDefaults.standard.bool(forKey: Keys.startOnLaunch)
        if let path = UserDefaults.standard.string(forKey: Keys.workspace) {
            let url = URL(fileURLWithPath: path)
            if Self.isWorkspace(url) { workspace = url }
        }
        backend.onMessage = { [weak self] msg in Task { @MainActor in self?.handle(msg) } }
        backend.onExit = { [weak self] code, tail in Task { @MainActor in self?.backendExited(code, tail) } }
    }

    static func isWorkspace(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("config.toml").path)
    }

    var dataDir: URL? {
        if let s = state?.dataDir ?? settings?.dataDir { return URL(fileURLWithPath: s) }
        return workspace?.appendingPathComponent("data")
    }

    var logDir: URL {
        if let s = settings?.logDir { return URL(fileURLWithPath: s) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ezviz-monitor")
    }

    // MARK: Workspace

    func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.title = "Chọn thư mục dự án EZVIZ Monitor"
        panel.message = "Chọn thư mục có config.toml và .env (thư mục ezviz-monitor)."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Self.isWorkspace(url) else {
            banner = "Thư mục \(url.lastPathComponent) không có config.toml. Hãy chọn thư mục dự án, hoặc chạy lệnh setup trước."
            return
        }
        Task {
            if status.isActive { await stop() }
            await playback.cancel()
            workspace = url
            UserDefaults.standard.set(url.path, forKey: Keys.workspace)
            await reloadAll()
        }
    }

    func reloadAll() async {
        await refreshStatus()
        await loadSettings()
        await checkLaunchAgent()
    }

    // MARK: Vòng đời giám sát

    func start() async {
        guard let workspace else { banner = BackendError.noWorkspace.errorDescription; return }
        guard !status.isActive, !backend.isRunning else { return }
        await checkLaunchAgent()
        if launchAgent?.running == true {
            status = .error("LaunchAgent cũ đang chạy giám sát. Bấm Chuyển đổi ở trên để dùng app thay thế.")
            return
        }
        userStopped = false
        status = .starting
        appendLocal(.info, "lifecycle", "Đang khởi động giám sát…")
        do {
            try backend.start(workspace: workspace)
        } catch {
            status = .error(error.localizedDescription)
            appendLocal(.error, "lifecycle", error.localizedDescription)
        }
    }

    func stop() async {
        guard backend.isRunning else { status = .stopped; return }
        userStopped = true
        status = .stopping
        await backend.stop()
        status = .stopped
        appendLocal(.info, "lifecycle", "Đã dừng giám sát")
        await refreshStatus()
    }

    func restart() async {
        await stop()
        await start()
    }

    /// Cmd+Q: dừng êm, trả về khi không còn tiến trình con.
    func shutdownForQuit() async {
        userStopped = true
        await playback.cancel()
        await backend.stop(timeout: 6)
        backend.killNow()
    }

    private func handle(_ msg: BackendMessage) {
        switch msg {
        case .hello:
            status = .running
        case let .state(s):
            state = s
            if status == .starting { status = .running }
        case let .activity(entry):
            activity.append(entry)
            if activity.count > Self.maxActivity { activity.removeFirst(activity.count - Self.maxActivity) }
        case let .result(id, ok, error, _):
            pending.removeValue(forKey: id)?.resume(returning: (ok, error))
        case let .fatal(code, message):
            status = .error(message)
            appendLocal(.error, "lifecycle", message)
            if code == "locked" { Task { await checkLaunchAgent() } }
        case .stopped, .unknown, .playback:
            break
        }
    }

    private func backendExited(_ code: Int32, _ tail: [String]) {
        for (_, cont) in pending { cont.resume(returning: (false, "Backend đã dừng")) }
        pending.removeAll()
        captureInFlight.removeAll()
        if case .error = status { return }
        if userStopped || code == 0 {
            status = .stopped
        } else {
            let last = tail.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "mã thoát \(code)"
            status = .error("Backend dừng bất thường: \(last)")
            appendLocal(.error, "lifecycle", "Backend dừng bất thường (mã \(code)). Xem log để biết chi tiết.")
        }
    }

    func appendLocal(_ level: ActivityLevel, _ category: String, _ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        activity.append(ActivityEntry(ts: ts, level: level, category: category, message: message))
    }

    // MARK: Lệnh

    /// Gửi yêu cầu "Phân tích hôm nay" vào thread Codex. Chỉ chạy khi người dùng bấm nút; không đụng tới backend giám sát.
    func analyzeToday() async {
        guard !codexInFlight else { return }
        guard let dir = dataDir else {
            codexResult = CodexSubmission(status: .blocked, day: CodexPrompt.displayDate(Date()),
                                          message: BackendError.noWorkspace.errorDescription ?? "Chưa chọn thư mục dự án", detail: nil)
            return
        }
        let settings = codexSettings
        let service = codexService
        codexInFlight = true
        defer { codexInFlight = false }
        let requested = Date()
        let result = await codexGate.run {
            await Task.detached(priority: .userInitiated) {
                await service.submit(settings, dataDir: dir, now: requested)
            }.value
        }
        guard let result else { return }
        codexResult = result
        let level: ActivityLevel
        switch result.status {
        case .queued: level = .info
        case .queuedResumeFailed: level = .warning
        case .failed, .blocked: level = .error
        }
        var text = "Yêu cầu phân tích ngày \(result.day) (gửi lúc \(TimeText.short(requested))): \(result.message)"
        if let detail = result.detail, !detail.isEmpty { text += " Chi tiết: \(detail)" }
        appendLocal(level, "codex", text)
    }

    func captureNow(_ camera: String) async {
        guard backend.isRunning else {
            captureNotes[camera] = (false, "Hãy bắt đầu giám sát trước khi chụp ngay.")
            return
        }
        captureNotes[camera] = nil
        captureInFlight.insert(camera)
        defer { captureInFlight.remove(camera) }
        let id = UUID().uuidString
        let (ok, error) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
            pending[id] = cont
            backend.send(.captureNow(camera: camera, id: id))
        }
        captureNotes[camera] = ok ? (true, "Đã chụp lúc \(TimeText.short(Date()))")
            : (false, "Chụp không được: \(error ?? "không rõ lỗi")")
        if ok { backend.send(.refresh) }
    }

    /// Số liệu khi giám sát đang dừng (đọc trực tiếp data/ và state DB qua `status --json`).
    func refreshStatus() async {
        guard let workspace, !backend.isRunning else { return }
        do {
            state = try await OneShot.json(MonitorState.self, ["status", "--json"], workspace: workspace)
        } catch {
            if case .stopped = status { banner = error.localizedDescription }
        }
    }

    func startPeriodicRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshStatus() }
        }
    }

    // MARK: Settings

    func loadSettings() async {
        guard let workspace else { return }
        do {
            settings = try await OneShot.json(SettingsInfo.self, ["settings", "get"], workspace: workspace)
            settingsError = nil
        } catch {
            settingsError = error.localizedDescription
        }
    }

    /// Ghi thay đổi (đã kiểm tra bằng backend). Đang chạy thì khởi động lại để áp dụng.
    @discardableResult
    func saveSettings(_ changes: [String: Any]) async -> CommandResult {
        guard let workspace else { return CommandResult(ok: false, error: BackendError.noWorkspace.errorDescription) }
        guard let input = try? JSONSerialization.data(withJSONObject: changes) else {
            return CommandResult(ok: false, error: "Không mã hoá được thay đổi")
        }
        let result: CommandResult
        do {
            result = try await OneShot.json(CommandResult.self, ["settings", "set"], workspace: workspace, input: input)
        } catch {
            return CommandResult(ok: false, error: error.localizedDescription)
        }
        if result.ok {
            await loadSettings()
            if status.isActive {
                appendLocal(.info, "lifecycle", "Đã lưu cài đặt; khởi động lại giám sát để áp dụng")
                await restart()
            } else {
                await refreshStatus()
            }
        }
        return result
    }

    func setCameraEnabled(_ name: String, _ enabled: Bool) async {
        if settings == nil { await loadSettings() }
        guard var cams = settings?.cameras, let i = cams.firstIndex(where: { $0.name == name }) else { return }
        cams[i].enabled = enabled
        let result = await saveSettings(["cameras": cams.map(Self.cameraDict)])
        if !result.ok { banner = result.error ?? "Không lưu được" }
    }

    static func cameraDict(_ c: SettingsCamera) -> [String: Any] {
        var d: [String: Any] = ["name": c.name, "serial": c.serial, "channel": c.channel, "enabled": c.enabled,
                                "door": c.door]
        if !c.doorDescription.isEmpty { d["door_description"] = c.doorDescription }
        if let s = c.snapshotSeconds { d["snapshot_seconds"] = s }
        return d
    }

    func testConnection() async -> CommandResult {
        guard let workspace else { return CommandResult(ok: false, error: BackendError.noWorkspace.errorDescription) }
        do {
            return try await OneShot.json(CommandResult.self, ["test-connection"], workspace: workspace)
        } catch {
            return CommandResult(ok: false, error: error.localizedDescription)
        }
    }

    func linkTelegram() async -> CommandResult {
        guard let workspace else { return CommandResult(ok: false, error: BackendError.noWorkspace.errorDescription) }
        do {
            let r = try await OneShot.json(CommandResult.self, ["telegram-link"], workspace: workspace)
            await loadSettings()
            return r
        } catch {
            return CommandResult(ok: false, error: error.localizedDescription)
        }
    }

    // MARK: LaunchAgent cũ

    func checkLaunchAgent() async {
        guard let workspace else { return }
        launchAgent = try? await OneShot.json(LaunchAgentStatus.self, ["migrate-launchagent", "--check"],
                                              workspace: workspace)
    }

    func migrateLaunchAgent() async {
        guard let workspace else { return }
        do {
            let r = try await OneShot.json(MigrationResult.self, ["migrate-launchagent"], workspace: workspace)
            if r.ok {
                var text = "Đã chuyển sang app: LaunchAgent cũ đã được gỡ"
                if let b = r.backup { text += ", bản sao lưu ở \(b)" }
                appendLocal(.info, "lifecycle", text)
                banner = nil
                if case .error = status { status = .stopped }
            } else {
                banner = r.error ?? "Chuyển đổi không thành công"
            }
        } catch {
            banner = error.localizedDescription
        }
        await checkLaunchAgent()
        await refreshStatus()
    }

    // MARK: Login item

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            banner = "Không đổi được Mở khi đăng nhập: \(error.localizedDescription)"
        }
        loginItemStatus = SMAppService.mainApp.status
    }

    // MARK: Finder

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func open(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func imageURL(_ relative: String?) -> URL? {
        guard let relative, let dataDir else { return nil }
        return dataDir.appendingPathComponent(relative)
    }
}
