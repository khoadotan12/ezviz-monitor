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
        case .stopped: return L("Đã dừng", "Stopped")
        case .starting: return L("Đang khởi động", "Starting")
        case .running: return L("Đang chạy", "Running")
        case .stopping: return L("Đang dừng", "Stopping")
        case .error: return L("Lỗi", "Error")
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
    /// Đang gửi thay đổi ngày nghỉ.
    var closedBusy = false
    /// Đang mở bảng "Đặt lịch nghỉ" ở Tổng quan.
    var planningClosedDays = false
    /// Kết quả Chụp ngay gần nhất của từng camera, hiện ngay trên thẻ camera.
    var captureNotes: [String: (ok: Bool, text: String)] = [:]
    var workspace: URL?
    /// Mục đang mở ở thanh bên.
    var section: SidebarItem? = .dashboard
    /// Tăng mỗi khi backend báo có file video thẻ nhớ mới (tự tải), để màn Video thẻ nhớ làm mới danh sách.
    var playbackSavedTick = 0
    var lastPlaybackSaved: (camera: String, date: String)?
    var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status

    private enum Keys: Sendable {
        static let workspace = "workspacePath"
        static let language = "language"
    }

    private let backend = BackendProcess()
    private var userStopped = false
    private var pending: [String: CheckedContinuation<(Bool, String?), Never>] = [:]
    private var refreshTimer: Timer?
    private var autoStart = AutoStartPolicy()
    private var launching = false
    private var quitting = false
    let cleanupDialog = CleanupDialog()
    /// Lúc app tự thử giám sát lại sau khi lỗi.
    var retryAt: Date? { autoStart.retryAt }
    static let maxActivity = 2000

    init() {
        LanguageStore.shared.current = Self.storedLanguage
        if let path = Self.defaults.string(forKey: Keys.workspace) {
            let url = URL(fileURLWithPath: path)
            if Self.isWorkspace(url) { workspace = url }
        }
        backend.onMessage = { [weak self] msg in Task { @MainActor in self?.handle(msg) } }
        backend.onExit = { [weak self] code, tail in Task { @MainActor in self?.backendExited(code, tail) } }
    }

    /// Cài đặt của app. Chế độ smoke test (EZVIZ_SMOKE_DIR) dùng bộ riêng, không đụng cài đặt thật của người dùng.
    nonisolated(unsafe) static let defaults: UserDefaults = SmokeHarness.isEnabled ? SmokeHarness.makeDefaults() : .standard

    nonisolated static var storedLanguage: AppLanguage { AppLanguage(stored: defaults.string(forKey: Keys.language)) }

    /// Đổi ngôn ngữ giao diện: có hiệu lực ngay, không khởi động lại giám sát.
    func setLanguage(_ language: AppLanguage) {
        Self.defaults.set(language.rawValue, forKey: Keys.language)
        LanguageStore.shared.current = language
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
        panel.title = L("Chọn thư mục dự án EZVIZ Monitor", "Choose the EZVIZ Monitor project folder")
        panel.message = L("Chọn thư mục có config.toml và .env (thư mục ezviz-monitor).", "Choose the folder that has config.toml and .env (the ezviz-monitor folder).")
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
            Self.defaults.set(url.path, forKey: Keys.workspace)
            autoStart.reset()
            await reloadAll()
            await autoStartIfNeeded()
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
        guard !quitting, !launching, !status.isActive, !backend.isRunning else { return }
        launching = true
        defer { launching = false }
        await checkLaunchAgent()
        guard !quitting else { return }
        if launchAgent?.running == true {
            status = .error("LaunchAgent cũ đang chạy giám sát. Bấm Chuyển đổi ở trên để dùng app thay thế.")
            return
        }
        userStopped = false
        status = .starting
        autoStart.started(at: Date())
        appendLocal(.info, "lifecycle", "Đang khởi động giám sát…")
        do {
            try backend.start(workspace: workspace)
        } catch {
            autoStart.failed(at: Date())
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

    /// Giờ mở cửa đang cấu hình (Settings nếu đã tải, không thì trạng thái gần nhất).
    var openingHours: OpeningHours? {
        let start = settings?.openStart ?? state?.openStart
        let end = settings?.openEnd ?? state?.openEnd
        guard let start, let end else { return nil }
        return OpeningHours(start: start, end: end, timeZone: state?.timezone)
    }

    /// App mở là giám sát: gọi khi mở app, mỗi 30 giây và khi Mac thức dậy. Backend lỗi thì tự thử lại, giãn dần.
    func autoStartIfNeeded(afterWake: Bool = false) async {
        guard !SmokeHarness.isEnabled, !quitting, status != .stopping else { return }
        let active = launching || status.isActive || backend.isRunning
        if afterWake, !active { autoStart.reset() }
        guard autoStart.shouldStart(now: Date(), isActive: active, hasWorkspace: workspace != nil,
                                    launchAgentRunning: launchAgent?.running == true) else { return }
        await start()
    }

    func restart() async {
        await stop()
        await start()
    }

    /// Cmd+Q: dừng êm, trả về khi không còn tiến trình con.
    func shutdownForQuit() async {
        quitting = true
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
            cleanupDialog.update(s.cleanupPrompt) { [weak self] prompt, confirm in
                Task { await self?.answerCleanup(prompt, confirm: confirm) }
            }
        case let .activity(entry):
            activity.append(entry)
            if activity.count > Self.maxActivity { activity.removeFirst(activity.count - Self.maxActivity) }
        case let .result(id, ok, error, _):
            pending.removeValue(forKey: id)?.resume(returning: (ok, error))
        case let .fatal(code, message):
            status = .error(message)
            appendLocal(.error, "lifecycle", message)
            if code == "locked" { Task { await checkLaunchAgent() } }
        case let .playbackSaved(camera, date):
            playbackSavedTick &+= 1
            lastPlaybackSaved = (camera, date)
        case .stopped, .unknown, .playback:
            break
        }
    }

    private func backendExited(_ code: Int32, _ tail: [String]) {
        for (_, cont) in pending { cont.resume(returning: (false, "Backend đã dừng")) }
        pending.removeAll()
        captureInFlight.removeAll()
        if !userStopped { autoStart.failed(at: Date()) }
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

    func captureNow(_ camera: String) async {
        guard backend.isRunning else {
            captureNotes[camera] = (false, "Giám sát chưa sẵn sàng, app đang tự bật lại. Chờ một chút rồi chụp lại.")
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

    /// Gửi câu trả lời của hộp thoại dọn dữ liệu cũ. Backend đang tắt thì hỏi lại khi nó chạy lại.
    func answerCleanup(_ prompt: CleanupPrompt, confirm: Bool) async {
        guard backend.isRunning else {
            cleanupDialog.forget()
            return
        }
        let id = UUID().uuidString
        let (ok, error) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
            pending[id] = cont
            backend.send(.cleanup(prompt: prompt.id, confirm: confirm, id: id))
        }
        guard !ok else { return }
        if backend.isRunning {
            if confirm { banner = "Không dọn được dữ liệu cũ: \(error ?? "không rõ lỗi")" }
        } else {
            cleanupDialog.forget()
        }
    }

    /// Đặt hoặc bỏ ngày nghỉ: có hiệu lực ngay, không khởi động lại giám sát. Trả về lỗi nếu không đổi được.
    @discardableResult
    func setClosed(_ days: [String], _ closed: Bool) async -> String? {
        var failure: String?
        if backend.isRunning {
            closedBusy = true
            defer { closedBusy = false }
            let id = UUID().uuidString
            let (ok, error) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
                pending[id] = cont
                backend.send(.closedDays(days: days, closed: closed, id: id))
            }
            if !ok { failure = "Không đổi được ngày nghỉ: \(error ?? "không rõ lỗi")" }
        } else {
            failure = "Giám sát chưa sẵn sàng, app đang tự bật lại. Chờ một chút rồi thử lại."
        }
        return failure
    }

    /// Lời nhắc trong hộp thoại đặt nghỉ hôm nay: nói rõ thứ gì sẽ bị xoá và lúc nào.
    var closedTodayWarning: String {
        let n = state?.media?.playbackToday ?? 0
        let past = openingHours?.isPastClosing(Date()) == true
        let time = openingHours?.closingText ?? "13:30"
        let videos = past
            ? L("Đã qua giờ đóng cửa nên \(n) video đã tải và ảnh app tự chụp hôm nay sẽ bị xoá NGAY.",
                "It is past closing time, so \(plural(n, "video")) downloaded today and today's automatic photos will be deleted NOW.")
            : L("Nếu tới \(time) chưa bấm Mở cửa lại, video đã tải (hiện có \(n)) và ảnh app tự chụp hôm nay sẽ bị xoá.",
                "Unless you reopen before \(time), today's downloaded videos (\(n) so far) and automatic photos will be deleted.")
        return L("Tới hết hôm nay app không tự chụp ảnh và không tự tải video; lượt đang tải sẽ dừng.",
                 "For the rest of today the app takes no automatic photos and downloads no video; running downloads stop.")
            + "\n\n" + videos + " "
            + L("Ảnh đã xoá không lấy lại được; video thì tải lại được từ thẻ nhớ nếu thẻ còn. Ảnh Chụp ngay, ảnh kèm sự kiện và video bạn tải tay sau khi đặt nghỉ vẫn giữ.",
                "Deleted photos cannot be recovered; videos can be downloaded again while the SD card still has them. Capture Now photos, event photos and videos you download by hand after this are kept.")
    }

    /// Hôm nay quán nghỉ, hoặc mở cửa lại.
    func setClosedToday(_ closed: Bool) async {
        guard let today = state?.today.date else { return }
        if let failure = await setClosed([today], closed) { banner = failure }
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
            Task { @MainActor in
                await self?.refreshStatus()
                await self?.autoStartIfNeeded()
            }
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
                autoStart.reset()
                await start()
            }
        }
        return result
    }

    static func cameraDict(_ c: SettingsCamera) -> [String: Any] {
        var d: [String: Any] = ["name": c.name, "serial": c.serial, "channel": c.channel, "enabled": c.enabled,
                                "door": c.door]
        if !c.doorDescription.isEmpty { d["door_description"] = c.doorDescription }
        if let s = c.snapshotSeconds { d["snapshot_seconds"] = s }
        if let a = c.autoPlayback { d["auto_playback"] = a }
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
                autoStart.reset()
            } else {
                banner = r.error ?? "Chuyển đổi không thành công"
            }
        } catch {
            banner = error.localizedDescription
        }
        await checkLaunchAgent()
        await refreshStatus()
        await autoStartIfNeeded()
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
