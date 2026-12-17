import ServiceManagement
import SwiftUI
import EZVIZMonitorCore

/// Cửa sổ Settings (Cmd+,). Mọi thay đổi được backend kiểm tra bằng đúng quy tắc của config.toml trước khi ghi.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.workspace == nil {
                OnboardingView().frame(width: 560, height: 360)
            } else if let s = model.settings {
                TabView {
                    GeneralTab(info: s).tabItem { Label("Chung", systemImage: "gearshape") }
                    ScheduleTab(info: s).tabItem { Label("Lịch chụp", systemImage: "clock") }
                    CamerasTab(info: s).tabItem { Label("Camera", systemImage: "video") }
                    NotificationsTab(info: s).tabItem { Label("Thông báo", systemImage: "bell") }
                    ConnectionTab(info: s).tabItem { Label("Kết nối", systemImage: "network") }
                    CodexTab().tabItem { Label("Codex", systemImage: "sparkles") }
                }
                .frame(width: 640)
                .id(s.project)
            } else {
                VStack(spacing: 12) {
                    if let err = model.settingsError {
                        Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        Button("Thử lại") { Task { await model.loadSettings() } }
                    } else {
                        ProgressView("Đang đọc cấu hình…")
                    }
                }
                .frame(width: 560, height: 300)
            }
        }
        .task { if model.settings == nil { await model.loadSettings() } }
    }
}

/// Nút Lưu + thông báo kết quả, dùng chung cho các tab.
private struct SaveBar: View {
    @Environment(AppModel.self) private var model
    let changes: () -> [String: Any]
    var dirty: Bool
    @State private var message: (ok: Bool, text: String)?
    @State private var saving = false

    var body: some View {
        HStack {
            if let message {
                Label(message.text, systemImage: message.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(message.ok ? .green : .red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.status.isActive { Text("Lưu sẽ khởi động lại giám sát").font(.caption).foregroundStyle(.secondary) }
            Button(saving ? "Đang lưu…" : "Lưu") {
                saving = true
                Task {
                    let r = await model.saveSettings(changes())
                    saving = false
                    message = r.ok ? (true, "Đã lưu") : (false, [r.field, r.error].compactMap { $0 }.joined(separator: ": "))
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!dirty || saving)
        }
    }
}

private struct GeneralTab: View {
    @Environment(AppModel.self) private var model
    let info: SettingsInfo
    @State private var dataDir = ""
    @State private var retention = 30

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Thư mục") {
                LabeledContent("Thư mục dự án") {
                    HStack {
                        Text(info.project).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Đổi…") { model.chooseWorkspace() }
                    }
                }
                LabeledContent("Thư mục dữ liệu") {
                    HStack {
                        TextField("data", text: $dataDir).frame(minWidth: 240)
                        Button("Chọn…") { pickDataDir() }
                    }
                }
                Text("Đường dẫn tương đối tính từ thư mục dự án. Thư mục dữ liệu không được chứa .env. Đổi thư mục không di chuyển dữ liệu cũ.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Lưu dữ liệu \(retention) ngày", value: $retention, in: 1...365)
            }
            Section("Khởi động") {
                Toggle("Mở EZVIZ Monitor khi đăng nhập", isOn: Binding(
                    get: { model.loginItemStatus == .enabled || model.loginItemStatus == .requiresApproval },
                    set: { model.setLaunchAtLogin($0) }))
                if model.loginItemStatus == .requiresApproval {
                    HStack {
                        Text("macOS cần bạn cho phép trong Cài đặt hệ thống → Mục đăng nhập.").font(.caption)
                        Button("Mở Cài đặt") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Toggle("Bắt đầu giám sát khi mở app", isOn: $model.startOnLaunch)
            }
            SaveBar(changes: {
                var c: [String: Any] = ["retention_days": retention]
                if dataDir != relativeDataDir { c["data_dir"] = dataDir }
                return c
            }, dirty: dataDir != relativeDataDir || retention != info.retentionDays)
        }
        .formStyle(.grouped)
        .onAppear {
            dataDir = relativeDataDir
            retention = info.retentionDays
            model.loginItemStatus = SMAppService.mainApp.status
        }
    }

    private var relativeDataDir: String {
        let p = info.project.hasSuffix("/") ? info.project : info.project + "/"
        return info.dataDir.hasPrefix(p) ? String(info.dataDir.dropFirst(p.count)) : info.dataDir
    }

    private func pickDataDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { dataDir = url.path }
    }
}

private struct ScheduleTab: View {
    let info: SettingsInfo
    @State private var openStart = Date()
    @State private var openEnd = Date()
    @State private var intervals: [String: Int] = [:]   // serial → -1 (mặc định) | 0 (tắt) | giây

    static let choices = [30, 60, 120, 300, 600, 900, 1800, 3600]

    var body: some View {
        Form {
            Section("Giờ mở cửa (khung đếm khách)") {
                DatePicker("Mở cửa", selection: $openStart, displayedComponents: .hourAndMinute)
                DatePicker("Đóng cửa", selection: $openEnd, displayedComponents: .hourAndMinute)
                Text("Ảnh định kỳ chỉ chụp trong khung giờ này. Ngoài giờ: chỉ báo và lưu sự kiện bất thường.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Chu kỳ chụp ảnh định kỳ") {
                ForEach(info.cameras) { cam in
                    Picker(selection: Binding(get: { intervals[cam.serial] ?? -1 },
                                              set: { intervals[cam.serial] = $0 })) {
                        Text("Mặc định (\(TimeText.interval(defaultFor(cam))))").tag(-1)
                        ForEach(Self.choices, id: \.self) { Text(TimeText.interval($0)).tag($0) }
                        Text("Tắt").tag(0)
                    } label: {
                        Text(cam.name + (cam.door ? " · cửa" : ""))
                    }
                    .disabled(!cam.enabled)
                }
                Text("Tối thiểu \(info.minSnapshotSeconds) giây để tránh giới hạn lượt gọi của EZVIZ.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SaveBar(changes: changes, dirty: isDirty)
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private func defaultFor(_ cam: SettingsCamera) -> Int {
        cam.door ? info.defaultDoorSnapshotSeconds : info.defaultSnapshotSeconds
    }

    private func load() {
        openStart = date(info.openStart)
        openEnd = date(info.openEnd)
        intervals = Dictionary(uniqueKeysWithValues: info.cameras.map { ($0.serial, $0.snapshotSeconds ?? -1) })
    }

    private func date(_ hhmm: String) -> Date {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval((TimeText.minutes(hhmm) ?? 0) * 60))
    }

    private func hhmm(_ d: Date) -> String {
        let c = Calendar.current
        return TimeText.hhmm(c.component(.hour, from: d) * 60 + c.component(.minute, from: d))
    }

    private var isDirty: Bool {
        hhmm(openStart) != info.openStart || hhmm(openEnd) != info.openEnd
            || info.cameras.contains { (intervals[$0.serial] ?? -1) != ($0.snapshotSeconds ?? -1) }
    }

    private func changes() -> [String: Any] {
        let cams = info.cameras.map { cam -> [String: Any] in
            var c = cam
            let v = intervals[cam.serial] ?? -1
            c.snapshotSeconds = v < 0 ? nil : v
            return AppModel.cameraDict(c)
        }
        return ["open_start": hhmm(openStart), "open_end": hhmm(openEnd), "cameras": cams]
    }
}

private struct CamerasTab: View {
    @Environment(AppModel.self) private var model
    let info: SettingsInfo
    @State private var cams: [SettingsCamera] = []
    @State private var account: [AccountCamera] = []
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        Form {
            Section("Camera đang theo dõi") {
                ForEach($cams) { $cam in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Tên", text: $cam.name).frame(width: 140)
                            Text("····" + cam.serial.suffix(4)).foregroundStyle(.secondary).monospaced()
                            Spacer()
                            Toggle("Bật", isOn: $cam.enabled)
                            Button(role: .destructive) { cams.removeAll { $0.serial == cam.serial } } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Bỏ camera này khỏi danh sách theo dõi (không xoá ảnh cũ)")
                        }
                        HStack {
                            Toggle("Camera hướng ra cửa (đếm khách)", isOn: Binding(
                                get: { cam.door },
                                set: { on in
                                    if on { for i in cams.indices { cams[i].door = false } }
                                    cam.door = on
                                }))
                            if cam.door {
                                TextField("Mô tả vị trí cửa", text: $cam.doorDescription)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("Cần đúng 1 camera cửa trong các camera đang bật. Tên chỉ gồm chữ không dấu, số, _ hoặc -.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Camera trong tài khoản EZVIZ") {
                HStack {
                    Button(checking ? "Đang tải…" : "Tải danh sách từ tài khoản") { Task { await loadAccount() } }
                        .disabled(checking)
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                }
                ForEach(account) { a in
                    HStack {
                        OnlineBadge(online: a.online)
                        Text(a.name)
                        Text(a.model).foregroundStyle(.secondary)
                        if a.encrypted {
                            Label("Đang mã hoá video", systemImage: "lock").font(.caption).foregroundStyle(.orange)
                                .help("Tool không giải mã ảnh. Tắt mã hoá trong app EZVIZ (app này không tự đổi cài đặt camera).")
                        }
                        Spacer()
                        if cams.contains(where: { $0.serial == a.serial }) {
                            Text("Đang theo dõi").foregroundStyle(.secondary)
                        } else {
                            Button("Thêm") { add(a) }
                        }
                    }
                }
            }
            SaveBar(changes: { ["cameras": cams.map(AppModel.cameraDict)] }, dirty: cams != info.cameras)
        }
        .formStyle(.grouped)
        .onAppear { cams = info.cameras }
    }

    private func add(_ a: AccountCamera) {
        let folded = a.name.folding(options: .diacriticInsensitive, locale: .current)
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
        var name = String(folded.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(32))
        if name.isEmpty { name = a.model.isEmpty ? String(a.serial.suffix(4)) : a.model }
        var unique = name, n = 2
        while cams.contains(where: { $0.name == unique }) { unique = "\(name)_\(n)"; n += 1 }
        cams.append(SettingsCamera(name: unique, serial: a.serial, model: a.model))
    }

    private func loadAccount() async {
        checking = true
        let r = await model.testConnection()
        checking = false
        error = r.ok ? nil : r.error
        account = r.cameras ?? []
    }
}

private struct NotificationsTab: View {
    @Environment(AppModel.self) private var model
    let info: SettingsInfo
    @State private var macos = true
    @State private var telegram = true
    @State private var token = ""
    @State private var linkResult: CommandResult?
    @State private var busy = false

    var body: some View {
        Form {
            Section("macOS") {
                Toggle("Hiện thông báo trên Mac", isOn: $macos)
            }
            Section("Telegram") {
                Toggle("Gửi thông báo qua Telegram", isOn: $telegram)
                LabeledContent("Token bot") {
                    Text(info.secrets.telegramBotToken == "set" ? "Đã đặt" : "Chưa đặt")
                        .foregroundStyle(info.secrets.telegramBotToken == "set" ? .green : .secondary)
                }
                LabeledContent("Chat") {
                    Text(info.secrets.telegramChatId == "set" ? "Đã kết nối" : "Chưa kết nối")
                        .foregroundStyle(info.secrets.telegramChatId == "set" ? .green : .secondary)
                }
                SecureField("Dán token mới từ @BotFather", text: $token)
                HStack {
                    Button("Lưu token") {
                        Task {
                            busy = true
                            let r = await model.saveSettings(["telegram_bot_token": token.trimmingCharacters(in: .whitespaces)])
                            busy = false
                            linkResult = r
                            if r.ok { token = "" }
                        }
                    }
                    .disabled(token.isEmpty || busy)
                    Button("Kết nối & gửi tin thử") {
                        Task { busy = true; linkResult = await model.linkTelegram(); busy = false }
                    }
                    .disabled(info.secrets.telegramBotToken != "set" || busy)
                    if busy { ProgressView().controlSize(.small) }
                }
                Text("Mở bot trong Telegram và gửi /start trước khi bấm Kết nối. Token chỉ được ghi vào .env, không hiện lại ở đây.")
                    .font(.caption).foregroundStyle(.secondary)
                if let r = linkResult {
                    Label(r.ok ? "Xong" : (r.error ?? "Không được"), systemImage: r.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(r.ok ? .green : .red)
                }
            }
            SaveBar(changes: { ["macos_notifications": macos, "telegram_enabled": telegram] },
                    dirty: macos != info.macosNotifications || telegram != info.telegramEnabled)
        }
        .formStyle(.grouped)
        .onAppear {
            macos = info.macosNotifications
            telegram = info.telegramEnabled
        }
    }
}

private struct ConnectionTab: View {
    @Environment(AppModel.self) private var model
    let info: SettingsInfo
    @State private var result: CommandResult?
    @State private var testing = false

    var body: some View {
        Form {
            Section("EZVIZ Open Platform") {
                LabeledContent("Máy chủ API", value: info.secrets.ezvizApiBase ?? "mặc định (tự chuyển vùng)")
                LabeledContent("appKey", value: info.secrets.ezvizAppKeyTail ?? "chưa đặt")
                LabeledContent("appSecret", value: info.secrets.ezvizAppSecret == "set" ? "Đã đặt" : "Chưa đặt")
                Text("appKey/appSecret nằm trong .env của thư mục dự án và không hiển thị ở đây. Đổi bằng cách sửa .env hoặc chạy lệnh setup.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(testing ? "Đang kiểm tra…" : "Kiểm tra kết nối") {
                        Task { testing = true; result = await model.testConnection(); testing = false }
                    }
                    .disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                }
                if let r = result {
                    if r.ok {
                        Label("Kết nối được · \(r.cameras?.count ?? 0) camera trong tài khoản", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                        ForEach(r.cameras ?? []) { a in
                            HStack { OnlineBadge(online: a.online); Text(a.name); Text(a.model).foregroundStyle(.secondary) }
                        }
                    } else {
                        Label(r.error ?? "Không kết nối được", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            Section("Log") {
                LabeledContent("Thư mục log") {
                    HStack {
                        Text(info.logDir).lineLimit(1).truncationMode(.middle)
                        Button("Mở") { model.open(URL(fileURLWithPath: info.logDir)) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Tab Codex (feature 004). Lưu ngay vào UserDefaults của máy này; không có Thread ID mặc định.
private struct CodexTab: View {
    @Environment(AppModel.self) private var model
    @State private var checks: [CodexCheck] = []
    @State private var testing = false
    @State private var detected: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Bật tích hợp Codex", isOn: $model.codexSettings.enabled)
                Text("Hiện nút \"Phân tích hôm nay\" trên thanh công cụ. Mỗi lần bấm gửi một lời nhắn gồm ngày hôm nay và đường dẫn thư mục dữ liệu vào thread Codex bên dưới. Không gửi ảnh, video hay thông tin đăng nhập; không tự gửi theo lịch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Codex CLI") {
                TextField("Đường dẫn", text: $model.codexSettings.executablePath,
                          prompt: Text(detected ?? "Không tự tìm thấy"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Text(model.codexSettings.executablePath.isEmpty
                         ? (detected.map { "Tự tìm thấy: \($0)" } ?? "Không tìm thấy Codex CLI ở các vị trí cài phổ biến.")
                         : "Đang dùng đường dẫn tự đặt. Xoá trống để tự tìm.")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("Chọn…") { chooseExecutable() }
                }
            }
            Section("Thread") {
                TextField("Codex Thread ID", text: $model.codexSettings.threadID,
                          prompt: Text("UUID hoặc tên thread"))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Text("Mở thread trong Codex rồi chép ID (dạng UUID) hoặc tên chính xác của thread. Giá trị chỉ lưu trên máy này.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Kiểm tra") {
                HStack {
                    Button(testing ? "Đang kiểm tra…" : "Kiểm tra kết nối") {
                        Task {
                            testing = true
                            let s = model.codexSettings, svc = model.codexService
                            checks = await Task.detached { await svc.testConnection(s) }.value
                            testing = false
                        }
                    }
                    .disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                    Spacer()
                    Text("Chỉ kiểm tra, không gửi tin nào vào Codex.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(checks) { c in
                    LabeledContent {
                        Text(c.detail).foregroundStyle(c.ok ? Color.secondary : Color.red)
                            .lineLimit(3).truncationMode(.middle)
                    } label: {
                        Label(c.title, systemImage: c.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(c.ok ? .green : .red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            let svc = model.codexService
            detected = await Task.detached { svc.detectExecutable() }.value
        }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.message = "Chọn file thực thi codex"
        if panel.runModal() == .OK, let url = panel.url { model.codexSettings.executablePath = url.path }
    }
}
