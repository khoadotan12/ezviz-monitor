import Foundation

/// Trạng thái backend gửi lên (message `state`, và `status --json`). Xem specs/002-macos-app/contracts/ipc.md.
public struct MonitorState: Codable, Equatable, Sendable {
    public var ts: String?
    public var startedAt: String?
    public var mode: String
    public var openStart: String
    public var openEnd: String
    public var timezone: String?
    public var lastSyncAt: String?
    public var nextCaptureAt: String?
    public var today: TodayCounts
    public var storageBytes: Int64
    public var dataDir: String
    public var cameras: [CameraState]
    public var monitoringPid: Int?
    public var mediaRetentionDays: Int?
    public var media: MediaCounts?
    public var cleanupPrompt: CleanupPrompt?

    /// Hôm nay quán nghỉ, và các ngày nghỉ từ hôm nay trở đi (010).
    public var closedToday: Bool?
    public var closedDays: [String]?

    public var isClosedToday: Bool { closedToday == true }
    /// Ngày nghỉ sắp tới, không kể hôm nay.
    public var upcomingClosed: [ClosedRange] { ClosedRange.group((closedDays ?? []).filter { $0 > today.date }) }
    public var isBusinessHours: Bool { mode == "business_hours" }
}

/// Số file ảnh và video thẻ nhớ đang có, và số app sẽ hỏi dọn vào ngày mai (của các ngày `deleteDays`, YYYY-MM-DD).
public struct MediaCounts: Codable, Equatable, Sendable {
    public var snapshotsToday: Int
    public var snapshotsTotal: Int
    public var snapshotsDeleteTomorrow: Int
    public var playbackToday: Int
    public var playbackTotal: Int
    public var playbackDeleteTomorrow: Int
    public var deleteDate: String

    public var deleteDays: [String]?

    /// "19/12", "19/12, 20/12"; nhiều hơn 2 ngày thì "17/12 … 20/12".
    public var deleteDay: String {
        let days = (deleteDays ?? [deleteDate]).map(DayText.short)
        return days.count > 2 ? "\(days[0]) … \(days[days.count - 1])" : days.joined(separator: ", ")
    }
}

public struct TodayCounts: Codable, Equatable, Sendable {
    public var date: String
    public var snapshots: Int
    public var events: Int
}

public struct CameraState: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var serialTail: String?
    public var model: String?
    public var door: Bool
    public var doorDescription: String?
    public var enabled: Bool
    public var online: Bool?
    public var missingFromAccount: Bool?
    public var snapshotSeconds: Int
    public var lastCaptureAt: String?
    public var lastCaptureImage: String?
    public var nextCaptureAt: String?
    public var lastError: String?
    public var autoPlayback: AutoPlaybackStatus?

    public var id: String { name }
}

public enum ActivityLevel: String, Codable, CaseIterable, Sendable {
    case info, warning, error
}

/// Tự tải video thẻ nhớ theo khung 30 phút (005), cho một camera.
public struct AutoPlaybackStatus: Codable, Equatable, Sendable {
    public struct Current: Codable, Equatable, Sendable {
        public var date: String
        public var window: String
        public var progress: Double
        public var message: String?
        public var startedAt: String?
    }

    public struct Last: Codable, Equatable, Sendable {
        public var date: String
        public var window: String
        public var status: String
        public var finishedAt: String?
        public var segmentsOk: Int?
        public var segmentsTotal: Int?
        public var newFiles: Int?
        public var missing: [String]?
        public var message: String?

        /// "đủ", "thiếu 08:15–08:20" hoặc "lỗi" cho dòng kết quả gần nhất.
        public var summary: String {
            let ok = segmentsOk ?? 0, total = segmentsTotal ?? 0
            switch status {
            case "done": return L("\(window): đủ \(ok)/\(total) đoạn", "\(window): all \(ok)/\(total) segments")
            case "partial": return "\(window): " + L("thiếu ", "missing ") + (missing ?? []).joined(separator: ", ")
            default: return "\(window): " + L("không tải được", "download failed")
                + ((message ?? "").isEmpty ? "" : " — \(MessageText.show(message!))")
            }
        }
    }

    public var enabled: Bool
    public var nextRunAt: String?
    public var current: Current?
    public var queued: Int
    public var waitingReason: String?
    public var todayDone: Int
    public var todayWindows: Int
    public var gapsToday: [String]
    public var last: Last?
    public var savedAt: String?
}

public struct ActivityEntry: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var ts: String
    public var level: ActivityLevel
    public var category: String
    public var message: String

    enum CodingKeys: String, CodingKey { case ts, level, category, message }

    public init(ts: String, level: ActivityLevel, category: String, message: String) {
        self.ts = ts
        self.level = level
        self.category = category
        self.message = message
    }
}

/// `settings get`.
public struct SettingsInfo: Codable, Equatable, Sendable {
    public var project: String
    public var dataDir: String
    public var logDir: String
    public var retentionDays: Int
    public var mediaRetentionDays: Int?
    public var playbackAuto: Bool?
    public var openStart: String
    public var openEnd: String
    public var defaultSnapshotSeconds: Int
    public var defaultDoorSnapshotSeconds: Int
    public var minSnapshotSeconds: Int
    public var macosNotifications: Bool
    public var telegramEnabled: Bool
    public var cameras: [SettingsCamera]
    public var secrets: SecretsInfo
}

public struct SettingsCamera: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var serial: String
    public var channel: Int
    public var enabled: Bool
    public var door: Bool
    public var doorDescription: String
    public var snapshotSeconds: Int?
    public var effectiveSnapshotSeconds: Int?
    public var model: String?
    public var autoPlayback: Bool?

    public var id: String { serial }

    public init(name: String, serial: String, channel: Int = 1, enabled: Bool = true, door: Bool = false,
                doorDescription: String = "", snapshotSeconds: Int? = nil, effectiveSnapshotSeconds: Int? = nil,
                model: String? = nil) {
        self.name = name
        self.serial = serial
        self.channel = channel
        self.enabled = enabled
        self.door = door
        self.doorDescription = doorDescription
        self.snapshotSeconds = snapshotSeconds
        self.effectiveSnapshotSeconds = effectiveSnapshotSeconds
        self.model = model
    }
}

/// Chỉ cho biết secret đã đặt hay chưa; không bao giờ chứa giá trị.
public struct SecretsInfo: Codable, Equatable, Sendable {
    public var ezvizAppKey: String
    public var ezvizAppKeyTail: String?
    public var ezvizAppSecret: String
    public var ezvizApiBase: String?
    public var telegramBotToken: String
    public var telegramChatId: String
}

/// `settings set` khi lỗi, `telegram-link`, `test-connection`.
public struct CommandResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var field: String?
    public var error: String?
    public var changed: [String]?
    public var apiBase: String?
    public var cameras: [AccountCamera]?

    public init(ok: Bool, field: String? = nil, error: String? = nil, changed: [String]? = nil,
                apiBase: String? = nil, cameras: [AccountCamera]? = nil) {
        self.ok = ok
        self.field = field
        self.error = error
        self.changed = changed
        self.apiBase = apiBase
        self.cameras = cameras
    }
}

public struct AccountCamera: Codable, Equatable, Identifiable, Sendable {
    public var serial: String
    public var name: String
    public var model: String
    public var online: Bool
    public var encrypted: Bool
    public var id: String { serial }
}

/// `migrate-launchagent --check`.
public struct LaunchAgentStatus: Codable, Equatable, Sendable {
    public var installed: Bool
    public var loaded: Bool
    public var running: Bool
    public var helperApp: Bool

    public var needsMigration: Bool { installed || loaded }
}

public struct MigrationResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var stopped: Bool?
    public var backup: String?
    public var helperAppRemoved: Bool?
    public var error: String?
}

public enum JSONCoding {
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys]
        return e
    }
}
