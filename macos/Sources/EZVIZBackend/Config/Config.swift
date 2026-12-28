import Foundation

/// Cấu hình thiếu hoặc sai (mã thoát 2). Tên trường và câu lỗi giống hệt bản Python (100 FR-S02);
/// tests/shared/config_cases.json giữ hai bản khớp nhau.
public struct ConfigError: Error, Equatable, CustomStringConvertible {
    public let field: String
    public let message: String
    public init(_ field: String, _ message: String) { self.field = field; self.message = message }
    public var description: String { "\(field): \(message)" }
}

public struct Secrets: Sendable {
    public static let defaultAPIBase = "https://open.ezvizlife.com"
    public let appKey: String
    public let appSecret: String
    public let apiBase: String
    public var telegramToken = ""
    public var telegramChat = ""

    public static func load(project: String) throws -> Secrets {
        let env = DotEnv.load(project: project)
        env.values.forEach(Redactor.register)
        guard FileManager.default.fileExists(atPath: project + "/.env") else {
            throw ConfigError(".env", "không tìm thấy file. Chạy: cp .env.example .env rồi điền appKey/appSecret.")
        }
        func required(_ key: String) throws -> String {
            guard let v = env[key], !v.isEmpty else { throw ConfigError(key, "chưa điền trong .env") }
            return v
        }
        let key = try required("EZVIZ_APP_KEY"), secret = try required("EZVIZ_APP_SECRET")
        var base = env["EZVIZ_API_BASE"].flatMap { $0.isEmpty ? nil : $0 } ?? defaultAPIBase
        while base.hasSuffix("/") { base.removeLast() }
        return Secrets(appKey: key, appSecret: secret, apiBase: base, telegramToken: env["TELEGRAM_BOT_TOKEN"] ?? "",
                       telegramChat: env["TELEGRAM_CHAT_ID"] ?? "")
    }
}

public enum AlarmTypes: Equatable, Sendable {
    case all
    case only([Int])
}

public struct Schedule: Equatable, Sendable {
    /// Phút tính từ 0 giờ.
    public var openStart = 6 * 60
    public var openEnd = 13 * 60 + 30
    public var dailyJobDelayMinutes = 15
    public var alarmPollSeconds = 60
    public var statusPollSeconds = 120
    public var sdCheckHours = 6
    public var snapshotMinutes = 15
    public var doorSnapshotSeconds = 60

    public static func hhmm(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

public struct ClipSettings: Equatable, Sendable {
    public var enabled = false
    public var preSeconds = 5
    public var postSeconds = 10
    public var mergeGapSeconds = 10
    public var maxSeconds = 60
    public var maxConcurrent = 2
    public var height = 720
    public var fps = 10
    public var keepSource = false
}

public struct Camera: Equatable, Sendable {
    public var name: String
    public var serial: String
    public var channel = 1
    public var door = false
    public var doorDescription = ""
    public var enabled = true
    /// nil = theo `schedule`; 0 = tắt chụp định kỳ.
    public var snapshotSeconds: Int?
    public var autoPlayback = true

    public func snapshotInterval(_ schedule: Schedule) -> Int {
        snapshotSeconds ?? (door ? schedule.doorSnapshotSeconds : schedule.snapshotMinutes * 60)
    }
}

public struct Config: Equatable, Sendable {
    public var project: String
    public var dataDir: String
    public var retentionDays = 30
    public var mediaRetentionDays = 4
    public var schedule = Schedule()
    public var abnormalTypes = AlarmTypes.all
    public var notifyGroupSeconds = 60
    public var personTypes = AlarmTypes.all
    public var clips = ClipSettings()
    public var minFreeGB = 5.0
    public var notifyMacOS = true
    public var notifyTelegram = true
    public var playbackAuto = true
    public var cameras: [Camera] = []

    public var enabledCameras: [Camera] { cameras.filter(\.enabled) }
    public func camera(named name: String) throws -> Camera {
        guard let cam = cameras.first(where: { $0.name == name }) else {
            throw ConfigError("cameras", "không có camera tên '\(name)' trong config.toml")
        }
        return cam
    }
    public var doorCamera: Camera? { enabledCameras.first(where: \.door) }
    public var autoPlaybackCameras: [Camera] { playbackAuto ? enabledCameras.filter(\.autoPlayback) : [] }

    public static func load(project: String) throws -> Config {
        guard let data = FileManager.default.contents(atPath: project + "/config.toml") else {
            throw ConfigError("config.toml", "không tìm thấy file. Chạy: uv run ezviz-monitor setup")
        }
        return try parse(toml: String(decoding: data, as: UTF8.self), project: project)
    }

    public static func parse(toml: String, project: String) throws -> Config {
        let raw: [String: JSONValue]
        do { raw = try Toml.parse(toml) } catch { throw ConfigError("config.toml", "sai cú pháp TOML: \(error)") }
        return try parse(raw, project: project)
    }

    public static func parse(_ raw: [String: JSONValue], project: String) throws -> Config {
        let root = Section(raw, "")
        guard let dir = (raw["data_dir"] ?? .string("data")).string, !blank(dir) else {
            throw ConfigError("data_dir", "phải là đường dẫn")
        }
        let expanded = Paths.expandHome(dir)
        let dataDir = Paths.resolve(expanded.hasPrefix("/") ? expanded : project + "/" + expanded)
        if dataDir == Paths.resolve(project) {
            throw ConfigError("data_dir", "không được trùng thư mục dự án (sẽ lộ .env khi đưa cho ChatGPT)")
        }
        if FileManager.default.fileExists(atPath: dataDir + "/.env") {
            throw ConfigError("data_dir", "thư mục dữ liệu không được chứa .env")
        }
        var config = Config(project: project, dataDir: dataDir)
        config.retentionDays = try root.int("retention_days", 30, min: 1)
        config.mediaRetentionDays = try root.int("media_retention_days", 4, min: 1, max: 365)

        let s = try Section(raw, table: "schedule")
        config.schedule = Schedule(
            openStart: try s.time("open_start", "06:00"),
            openEnd: try s.time("open_end", "13:30"),
            dailyJobDelayMinutes: try s.int("daily_job_delay_minutes", 15, min: 0),
            alarmPollSeconds: try s.int("alarm_poll_seconds", 60, min: 30),
            statusPollSeconds: try s.int("status_poll_seconds", 120, min: 60),
            sdCheckHours: try s.int("sd_check_hours", 6, min: 1),
            snapshotMinutes: try s.int("snapshot_minutes", 15, min: 1),
            doorSnapshotSeconds: try s.int("door_snapshot_seconds", 60, min: 0)
        )
        if config.schedule.openStart >= config.schedule.openEnd {
            throw ConfigError("schedule.open_start", "phải sớm hơn schedule.open_end (chưa hỗ trợ qua nửa đêm)")
        }
        if (1..<30).contains(config.schedule.doorSnapshotSeconds) {
            throw ConfigError("schedule.door_snapshot_seconds", "phải là 0 (tắt) hoặc ≥ 30")
        }

        let a = try Section(raw, table: "abnormal")
        config.abnormalTypes = try a.types("alarm_types")
        config.notifyGroupSeconds = try a.int("notify_group_seconds", 60, min: 0)
        config.personTypes = try Section(raw, table: "customer").types("person_alarm_types")

        let c = try Section(raw, table: "clips")
        config.clips = ClipSettings(
            enabled: try c.bool("enabled", false),
            preSeconds: try c.int("pre_seconds", 5, min: 0),
            postSeconds: try c.int("post_seconds", 10, min: 0),
            mergeGapSeconds: try c.int("merge_gap_seconds", 10, min: 0),
            maxSeconds: try c.int("max_seconds", 60, min: 10, max: 300),
            maxConcurrent: try c.int("max_concurrent", 2, min: 1, max: 2),
            height: try c.int("height", 720, min: 1),
            fps: try c.int("fps", 10, min: 1),
            keepSource: try c.bool("keep_source", false)
        )

        switch try Section(raw, table: "disk").values["min_free_gb"] ?? .int(5) {
        case let .int(n) where n >= 0: config.minFreeGB = Double(n)
        case let .double(d) where !(d < 0): config.minFreeGB = d
        default: throw ConfigError("disk.min_free_gb", "phải là số ≥ 0")
        }

        let n = try Section(raw, table: "notify")
        config.notifyMacOS = try n.bool("macos", true)
        config.notifyTelegram = try n.bool("telegram", true)
        config.playbackAuto = try Section(raw, table: "playback").bool("auto", true)
        config.cameras = try cameras(raw["cameras"])
        return config
    }

    private static func cameras(_ raw: JSONValue?) throws -> [Camera] {
        guard let list = raw?.array, !list.isEmpty else {
            throw ConfigError("cameras", "cần ít nhất 1 camera [[cameras]]. Chạy: uv run ezviz-monitor setup")
        }
        var out: [Camera] = []
        var names: Set<String> = [], serials: Set<String> = []
        for (index, item) in list.enumerated() {
            let p = "cameras[\(index + 1)]"
            guard let values = item.object else { throw ConfigError(p, "phải là một bảng [[cameras]]") }
            let cam = Section(values, p + ".")
            guard let name = values["name"]?.string, validName(name) else {
                throw ConfigError("\(p).name", "chỉ gồm chữ không dấu, số, '_' hoặc '-', dài 1–32 ký tự")
            }
            if names.contains(name) { throw ConfigError("\(p).name", "tên '\(name)' bị trùng") }
            guard let serial = values["serial"]?.string, !blank(serial) else {
                throw ConfigError("\(p).serial", "chưa điền serial")
            }
            if serials.contains(serial) { throw ConfigError("\(p).serial", "serial '\(serial)' bị trùng") }
            guard let description = (values["door_description"] ?? .string("")).string else {
                throw ConfigError("\(p).door_description", "phải là chuỗi")
            }
            var snapshot: Int?
            if values["snapshot_seconds"] != nil {
                let seconds = try cam.int("snapshot_seconds", 0, min: 0, max: 86400)
                if (1..<30).contains(seconds) { throw ConfigError("\(p).snapshot_seconds", "phải là 0 (tắt) hoặc ≥ 30") }
                snapshot = seconds
            }
            names.insert(name)
            serials.insert(serial)
            out.append(Camera(
                name: name,
                serial: serial.trimmingCharacters(in: .whitespacesAndNewlines),
                channel: try cam.int("channel", 1, min: 1),
                door: try cam.bool("door", false),
                doorDescription: description,
                enabled: try cam.bool("enabled", true),
                snapshotSeconds: snapshot,
                autoPlayback: try cam.bool("auto_playback", true)
            ))
        }
        let enabled = out.filter(\.enabled)
        if enabled.isEmpty { throw ConfigError("cameras", "cần ít nhất 1 camera có enabled = true") }
        let doors = enabled.filter(\.door).count
        if doors != 1 {
            throw ConfigError("cameras.door", "cần đúng 1 camera hướng ra cửa (door = true) trong các camera đang bật, hiện có \(doors)")
        }
        return out
    }

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func validName(_ name: String) -> Bool {
        (1...32).contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
        }
    }
}

/// Một bảng TOML cùng tên của nó, để câu lỗi chỉ đúng trường.
private struct Section {
    let values: [String: JSONValue]
    let prefix: String

    init(_ values: [String: JSONValue], _ prefix: String) { self.values = values; self.prefix = prefix }

    init(_ raw: [String: JSONValue], table: String) throws {
        guard let o = (raw[table] ?? .object([:])).object else { throw ConfigError(table, "phải là một bảng [\(table)]") }
        self.init(o, table + ".")
    }

    func int(_ key: String, _ fallback: Int, min: Int? = nil, max: Int? = nil) throws -> Int {
        guard case let .int(n) = values[key] ?? .int(fallback) else { throw ConfigError(prefix + key, "phải là số nguyên") }
        if let min, n < min { throw ConfigError(prefix + key, "phải ≥ \(min)") }
        if let max, n > max { throw ConfigError(prefix + key, "phải ≤ \(max)") }
        return n
    }

    func bool(_ key: String, _ fallback: Bool) throws -> Bool {
        guard case let .bool(b) = values[key] ?? .bool(fallback) else { throw ConfigError(prefix + key, "phải là true hoặc false") }
        return b
    }

    func time(_ key: String, _ fallback: String) throws -> Int {
        let bytes = Array(((values[key] ?? .string(fallback)).string ?? "").utf8)
        func digit(_ i: Int) -> Int? { (48...57).contains(bytes[i]) ? Int(bytes[i]) - 48 : nil }
        guard bytes.count == 5, bytes[2] == 58, let a = digit(0), let b = digit(1), let c = digit(3), let d = digit(4) else {
            throw ConfigError(prefix + key, "phải có dạng \"HH:MM\"")
        }
        let hour = a * 10 + b, minute = c * 10 + d
        guard hour < 24, minute < 60 else { throw ConfigError(prefix + key, "giờ không hợp lệ, dạng \"HH:MM\"") }
        return hour * 60 + minute
    }

    func types(_ key: String) throws -> AlarmTypes {
        let value = values[key] ?? .string("all")
        if value == .string("all") { return .all }
        if let list = value.array, !list.isEmpty {
            let codes = list.compactMap { v -> Int? in if case let .int(n) = v { return n } else { return nil } }
            if codes.count == list.count { return .only(codes) }
        }
        throw ConfigError(prefix + key, "phải là \"all\" hoặc danh sách mã số, ví dụ [10002, 10014]")
    }
}
