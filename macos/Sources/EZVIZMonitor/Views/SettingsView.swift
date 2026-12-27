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
                    GeneralTab(info: s).tabItem { Label(L("Chung", "General"), systemImage: "gearshape") }
                    ScheduleTab(info: s).tabItem { Label(L("Lịch chụp", "Schedule"), systemImage: "clock") }
                    CamerasTab(info: s).tabItem { Label(L("Camera", "Cameras"), systemImage: "video") }
                    NotificationsTab(info: s).tabItem { Label(L("Thông báo", "Notifications"), systemImage: "bell") }
                    ConnectionTab(info: s).tabItem { Label(L("Kết nối", "Connection"), systemImage: "network") }
                }
                .frame(width: 640)
                .id(s.project)
            } else {
                VStack(spacing: 12) {
                    if let err = model.settingsError {
                        Label(MessageText.show(err), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        Button(L("Thử lại", "Try again")) { Task { await model.loadSettings() } }
                    } else {
                        ProgressView(L("Đang đọc cấu hình…", "Reading the configuration…"))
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
            if model.status.isActive { Text(L("Lưu sẽ khởi động lại giám sát", "Saving restarts monitoring")).font(.caption).foregroundStyle(.secondary) }
            Button(saving ? L("Đang lưu…", "Saving…") : L("Lưu", "Save")) {
                saving = true
                Task {
                    let r = await model.saveSettings(changes())
                    saving = false
                    message = r.ok ? (true, L("Đã lưu", "Saved"))
                        : (false, [r.field, r.error.map(MessageText.show)].compactMap { $0 }.joined(separator: ": "))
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
    @State private var mediaDays = 4

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LanguagePicker()
                Text(L("Đổi là có hiệu lực ngay. Thanh menu của macOS đổi theo ở lần mở app sau. Tin Telegram, thông báo macOS và file log vẫn là tiếng Việt.",
                       "Takes effect immediately. The macOS menu bar changes the next time you open the app. Telegram messages, macOS notifications and log files stay in Vietnamese."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Thư mục", "Folders")) {
                LabeledContent(L("Thư mục dự án", "Project folder")) {
                    HStack {
                        Text(info.project).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button(L("Đổi…", "Change…")) { model.chooseWorkspace() }
                    }
                }
                LabeledContent(L("Thư mục dữ liệu", "Data folder")) {
                    HStack {
                        TextField("data", text: $dataDir).frame(minWidth: 240)
                        Button(L("Chọn…", "Choose…")) { pickDataDir() }
                    }
                }
                Text(L("Đường dẫn tương đối tính từ thư mục dự án. Thư mục dữ liệu không được chứa .env. Đổi thư mục không di chuyển dữ liệu cũ.", "Relative paths start at the project folder. The data folder must not contain .env. Changing the folder does not move existing data."))
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(L("Lưu events.jsonl và clip \(retention) ngày", "Keep events.jsonl and clips for \(plural(retention, "day"))"), value: $retention, in: 1...365)
                Stepper(L("Mỗi ngày hỏi xoá ảnh và video từ \(mediaDays) ngày trước trở về trước",
                          "Each day, ask to delete photos and videos from \(plural(mediaDays, "day")) ago or earlier"), value: $mediaDays, in: 1...365)
                Text(L("Ví dụ chọn 4 thì ngày 22/12 app hỏi xoá ảnh trong snapshots/ và video trong playback/ của ngày 18/12 và mọi ngày cũ hơn. Bấm Huỷ thì giữ nguyên và hôm sau hỏi lại; các ngày mới hơn không bị đụng tới. Không đụng tới file đang tải, file lạ hay thư mục khác.", "For example, with 4 the app asks on 22/12 to delete the photos in snapshots/ and videos in playback/ of 18/12 and every earlier day. If you cancel, they are kept and the app asks again the next day; newer days are not touched. It never touches files being downloaded, unknown files or other folders."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Khởi động", "Startup")) {
                Toggle(L("Mở EZVIZ Monitor khi đăng nhập", "Open EZVIZ Monitor at login"), isOn: Binding(
                    get: { model.loginItemStatus == .enabled || model.loginItemStatus == .requiresApproval },
                    set: { model.setLaunchAtLogin($0) }))
                if model.loginItemStatus == .requiresApproval {
                    HStack {
                        Text(L("macOS cần bạn cho phép trong Cài đặt hệ thống → Mục đăng nhập.", "macOS needs your permission in System Settings → Login Items.")).font(.caption)
                        Button(L("Mở Cài đặt", "Open Settings")) { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Text(L("App mở là tự giám sát, kể cả ngoài giờ mở cửa. Giám sát chỉ dừng khi bạn thoát app; nếu lỗi thì app tự thử lại.", "The app monitors whenever it is open, also outside opening hours. Monitoring stops only when you quit the app; after an error the app retries by itself."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            SaveBar(changes: {
                var c: [String: Any] = ["retention_days": retention, "media_retention_days": mediaDays]
                if dataDir != relativeDataDir { c["data_dir"] = dataDir }
                return c
            }, dirty: dataDir != relativeDataDir || retention != info.retentionDays
                || mediaDays != (info.mediaRetentionDays ?? 4))
        }
        .formStyle(.grouped)
        .onAppear {
            dataDir = relativeDataDir
            retention = info.retentionDays
            mediaDays = info.mediaRetentionDays ?? 4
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
    @State private var autoPlayback: [String: Bool] = [:]  // serial → tự tải video thẻ nhớ

    static let choices = [30, 60, 120, 300, 600, 900, 1800, 3600]

    var body: some View {
        Form {
            Section(L("Giờ mở cửa (khung đếm khách)", "Opening hours (customer counting)")) {
                DatePicker(L("Mở cửa", "Opens"), selection: $openStart, displayedComponents: .hourAndMinute)
                DatePicker(L("Đóng cửa", "Closes"), selection: $openEnd, displayedComponents: .hourAndMinute)
                Text(L("Ảnh định kỳ và video thẻ nhớ chỉ lấy trong khung giờ này (mặc định 06:00–13:30). Ngoài giờ: chỉ lưu sự kiện; thông báo phát hiện người đã tắt.", "Scheduled photos and SD card video are collected only in these hours (default 06:00–13:30). After hours only events are saved; person-detected notifications are off."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ClosedDaysSection()
            Section(L("Chu kỳ chụp ảnh định kỳ", "Scheduled photo interval")) {
                ForEach(info.cameras) { cam in
                    Picker(selection: Binding(get: { intervals[cam.serial] ?? -1 },
                                              set: { intervals[cam.serial] = $0 })) {
                        Text(L("Mặc định", "Default") + " (\(TimeText.interval(defaultFor(cam))))").tag(-1)
                        ForEach(Self.choices, id: \.self) { Text(TimeText.interval($0)).tag($0) }
                        Text(L("Tắt", "Off")).tag(0)
                    } label: {
                        Text(cam.name + (cam.door ? L(" · cửa", " · door") : ""))
                    }
                    .disabled(!cam.enabled)
                }
                Text(L("Tối thiểu \(info.minSnapshotSeconds) giây để tránh giới hạn lượt gọi của EZVIZ.",
                       "At least \(info.minSnapshotSeconds) seconds, to stay under the EZVIZ call limit."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Tự tải video thẻ nhớ", "Automatic SD card video download")) {
                ForEach(info.cameras) { cam in
                    Toggle(cam.name + (cam.door ? L(" · cửa", " · door") : ""), isOn: Binding(
                        get: { autoPlayback[cam.serial] ?? true }, set: { autoPlayback[cam.serial] = $0 }))
                        .disabled(!cam.enabled)
                }
                Text(L("Khi đang giám sát, app tải video giờ mở cửa theo khung 30 phút, sau khi khung kết thúc 8 giây; khung cuối tải sau giờ đóng cửa. Mở máy muộn thì tải bù từ đầu ngày. Độc lập với ảnh định kỳ.", "While monitoring, the app downloads the opening-hours video in 30-minute windows, 8 seconds after each window ends; the last one comes after closing time. If the Mac is turned on late, the app catches up from the start of the day. This is independent of scheduled photos."))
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
        autoPlayback = Dictionary(uniqueKeysWithValues: info.cameras.map { ($0.serial, $0.autoPlayback ?? true) })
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
            || info.cameras.contains { (autoPlayback[$0.serial] ?? true) != ($0.autoPlayback ?? true) }
    }

    private func changes() -> [String: Any] {
        let cams = info.cameras.map { cam -> [String: Any] in
            var c = cam
            let v = intervals[cam.serial] ?? -1
            c.snapshotSeconds = v < 0 ? nil : v
            c.autoPlayback = autoPlayback[cam.serial] ?? true
            return AppModel.cameraDict(c)
        }
        return ["open_start": hhmm(openStart), "open_end": hhmm(openEnd), "cameras": cams]
    }
}

/// Bảng chọn ngày nghỉ mở từ Tổng quan; cùng nội dung với mục Ngày nghỉ trong tab Lịch chụp.
struct ClosedDaysSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form { ClosedDaysSection() }
                .formStyle(.grouped)
            Divider()
            HStack {
                if model.status != .running {
                    Text(L("Chờ giám sát chạy xong mới đổi được ngày nghỉ.", "You can change closed days once monitoring is running."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Xong", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 420)
    }
}

/// Lịch nghỉ (010): thêm hoặc bỏ là có hiệu lực ngay, không cần bấm Lưu.
private struct ClosedDaysSection: View {
    @Environment(AppModel.self) private var model
    @State private var from = Date()
    @State private var to = Date()
    @State private var failure: String?
    @State private var confirmToday = false

    var body: some View {
        Section(L("Ngày nghỉ", "Closed days")) {
            let limit = Date()...(Calendar.current.date(byAdding: .day, value: 365, to: Date()) ?? Date())
            DatePicker(L("Từ ngày", "From"), selection: $from, in: limit, displayedComponents: .date)
            DatePicker(L("Đến hết ngày", "Through"), selection: $to, in: limit, displayedComponents: .date)
            HStack {
                if let failure {
                    Label(MessageText.show(failure), systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                }
                Spacer()
                Button(L("Thêm ngày nghỉ", "Add closed days")) {
                    // Có hôm nay thì video hôm nay sẽ bị xoá: hỏi lại như nút ở Tổng quan.
                    let days = ClosedRange.days(from: from, to: to)
                    if let today = model.state?.today.date, days.contains(today), model.state?.isClosedToday != true {
                        confirmToday = true
                    } else {
                        change(days, true)
                    }
                }
                    .disabled(locked)
            }
            ForEach(ClosedRange.group(model.state?.closedDays ?? [])) { range in
                HStack {
                    Label(range.text, systemImage: "calendar.badge.minus").monospacedDigit()
                    if range.days.count > 1 {
                        Text(L("\(range.days.count) ngày", plural(range.days.count, "day"))).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Bỏ", "Remove")) { change(range.days, false) }.disabled(locked)
                }
            }
            Text(L("Ngày nghỉ app không tự chụp ảnh và không tự tải video; sự kiện camera vẫn được lưu. Tới giờ đóng cửa mà vẫn là ngày nghỉ thì video và ảnh tự chụp của ngày đó có trước khi đặt nghỉ bị xoá. Có hiệu lực ngay, không cần bấm Lưu.",
                   "On closed days the app takes no automatic photos and downloads no video; camera events are still saved. If the day is still closed at closing time, that day's videos and automatic photos from before you marked it closed are deleted. Takes effect immediately, no need to click Save."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog(L("Hôm nay quán nghỉ?", "Closed today?"), isPresented: $confirmToday) {
            Button(L("Thêm ngày nghỉ", "Add closed days"), role: .destructive) { change(ClosedRange.days(from: from, to: to), true) }
            Button(L("Huỷ", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.closedTodayWarning)
        }
        .onChange(of: from) { if to < from { to = from } }
        .onChange(of: to) { if to < from { from = to } }
    }

    private var locked: Bool { model.status != .running || model.closedBusy }

    private func change(_ days: [String], _ closed: Bool) {
        failure = nil
        Task { failure = await model.setClosed(days, closed) }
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
            Section(L("Camera đang theo dõi", "Watched cameras")) {
                ForEach($cams) { $cam in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField(L("Tên", "Name"), text: $cam.name).frame(width: 140)
                            Text("····" + cam.serial.suffix(4)).foregroundStyle(.secondary).monospaced()
                            Spacer()
                            Toggle(L("Bật", "On"), isOn: $cam.enabled)
                            Button(role: .destructive) { cams.removeAll { $0.serial == cam.serial } } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(L("Bỏ camera này khỏi danh sách theo dõi (không xoá ảnh cũ)", "Stop watching this camera (existing photos are kept)"))
                        }
                        HStack {
                            Toggle(L("Camera hướng ra cửa (đếm khách)", "Camera facing the door (customer counting)"), isOn: Binding(
                                get: { cam.door },
                                set: { on in
                                    if on { for i in cams.indices { cams[i].door = false } }
                                    cam.door = on
                                }))
                            if cam.door {
                                TextField(L("Mô tả vị trí cửa", "Describe the door view"), text: $cam.doorDescription)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text(L("Cần đúng 1 camera cửa trong các camera đang bật. Tên chỉ gồm chữ không dấu, số, _ hoặc -.", "Exactly 1 enabled camera must be the door camera. Names may use only unaccented letters, digits, _ or -."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Camera trong tài khoản EZVIZ", "Cameras in the EZVIZ account")) {
                HStack {
                    Button(checking ? L("Đang tải…", "Loading…") : L("Tải danh sách từ tài khoản", "Load the list from the account")) { Task { await loadAccount() } }
                        .disabled(checking)
                    if let error { Text(MessageText.show(error)).foregroundStyle(.red).font(.callout) }
                }
                ForEach(account) { a in
                    HStack {
                        OnlineBadge(online: a.online)
                        Text(a.name)
                        Text(a.model).foregroundStyle(.secondary)
                        if a.encrypted {
                            Label(L("Đang mã hoá video", "Video is encrypted"), systemImage: "lock").font(.caption).foregroundStyle(.orange)
                                .help(L("Tool không giải mã ảnh. Tắt mã hoá trong app EZVIZ (app này không tự đổi cài đặt camera).", "Encrypted images cannot be read. Turn off encryption in the EZVIZ app (this app does not change camera settings)."))
                        }
                        Spacer()
                        if cams.contains(where: { $0.serial == a.serial }) {
                            Text(L("Đang theo dõi", "Watching")).foregroundStyle(.secondary)
                        } else {
                            Button(L("Thêm", "Add")) { add(a) }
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
                Toggle(L("Hiện thông báo trên Mac", "Show notifications on this Mac"), isOn: $macos)
            }
            Section("Telegram") {
                Toggle(L("Gửi thông báo qua Telegram", "Send notifications to Telegram"), isOn: $telegram)
                LabeledContent(L("Token bot", "Bot token")) {
                    Text(info.secrets.telegramBotToken == "set" ? L("Đã đặt", "Set") : L("Chưa đặt", "Not set"))
                        .foregroundStyle(info.secrets.telegramBotToken == "set" ? .green : .secondary)
                }
                LabeledContent("Chat") {
                    Text(info.secrets.telegramChatId == "set" ? L("Đã kết nối", "Connected") : L("Chưa kết nối", "Not connected"))
                        .foregroundStyle(info.secrets.telegramChatId == "set" ? .green : .secondary)
                }
                SecureField(L("Dán token mới từ @BotFather", "Paste a new token from @BotFather"), text: $token)
                HStack {
                    Button(L("Lưu token", "Save token")) {
                        Task {
                            busy = true
                            let r = await model.saveSettings(["telegram_bot_token": token.trimmingCharacters(in: .whitespaces)])
                            busy = false
                            linkResult = r
                            if r.ok { token = "" }
                        }
                    }
                    .disabled(token.isEmpty || busy)
                    Button(L("Kết nối & gửi tin thử", "Connect & send a test message")) {
                        Task { busy = true; linkResult = await model.linkTelegram(); busy = false }
                    }
                    .disabled(info.secrets.telegramBotToken != "set" || busy)
                    if busy { ProgressView().controlSize(.small) }
                }
                Text(L("Mở bot trong Telegram và gửi /start trước khi bấm Kết nối. Token chỉ được ghi vào .env, không hiện lại ở đây.", "Open the bot in Telegram and send /start before you click Connect. The token is written only to .env and is not shown here again."))
                    .font(.caption).foregroundStyle(.secondary)
                if let r = linkResult {
                    Label(r.ok ? L("Xong", "Done") : (r.error.map(MessageText.show) ?? L("Không được", "Failed")), systemImage: r.ok ? "checkmark.circle" : "exclamationmark.triangle")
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
                LabeledContent(L("Máy chủ API", "API server"), value: info.secrets.ezvizApiBase ?? L("mặc định (tự chuyển vùng)", "default (region chosen automatically)"))
                LabeledContent("appKey", value: info.secrets.ezvizAppKeyTail ?? L("chưa đặt", "not set"))
                LabeledContent("appSecret", value: info.secrets.ezvizAppSecret == "set" ? L("Đã đặt", "Set") : L("Chưa đặt", "Not set"))
                Text(L("appKey/appSecret nằm trong .env của thư mục dự án và không hiển thị ở đây. Đổi bằng cách sửa .env hoặc chạy lệnh setup.", "appKey/appSecret are in the project folder's .env and are not shown here. To change them, edit .env or run the setup command."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(testing ? L("Đang kiểm tra…", "Testing…") : L("Kiểm tra kết nối", "Test connection")) {
                        Task { testing = true; result = await model.testConnection(); testing = false }
                    }
                    .disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                }
                if let r = result {
                    if r.ok {
                        Label(L("Kết nối được · \(r.cameras?.count ?? 0) camera trong tài khoản",
                                "Connected · \(plural(r.cameras?.count ?? 0, "camera")) in the account"), systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                        ForEach(r.cameras ?? []) { a in
                            HStack { OnlineBadge(online: a.online); Text(a.name); Text(a.model).foregroundStyle(.secondary) }
                        }
                    } else {
                        Label(r.error.map(MessageText.show) ?? L("Không kết nối được", "Could not connect"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            Section("Log") {
                LabeledContent(L("Thư mục log", "Log folder")) {
                    HStack {
                        Text(info.logDir).lineLimit(1).truncationMode(.middle)
                        Button(L("Mở", "Open")) { model.open(URL(fileURLWithPath: info.logDir)) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
