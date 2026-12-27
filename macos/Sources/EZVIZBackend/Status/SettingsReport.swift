import Foundation

/// Các lệnh một lần chỉ đọc cho cửa sổ Settings (002 contracts/ipc.md).
public enum SettingsReport {
    /// `settings get`: cấu hình đang dùng; secret chỉ báo đã điền hay chưa.
    public static func settings(paths: Paths, state: StateReader) throws -> [String: JSONValue] {
        let config = try Config.load(project: paths.project)
        let env = DotEnv.load(project: paths.project)
        func filled(_ key: String) -> Bool { !(env[key] ?? "").isEmpty }
        func mark(_ key: String) -> JSONValue { .string(filled(key) ? "set" : "not_set") }
        return [
            "project": .string(paths.project),
            "data_dir": .string(config.dataDir),
            "log_dir": .string(paths.logDir),
            "retention_days": .int(config.retentionDays),
            "media_retention_days": .int(config.mediaRetentionDays),
            "playback_auto": .bool(config.playbackAuto),
            "open_start": .string(Schedule.hhmm(config.schedule.openStart)),
            "open_end": .string(Schedule.hhmm(config.schedule.openEnd)),
            "default_snapshot_seconds": .int(config.schedule.snapshotMinutes * 60),
            "default_door_snapshot_seconds": .int(config.schedule.doorSnapshotSeconds),
            "min_snapshot_seconds": .int(30),
            "macos_notifications": .bool(config.notifyMacOS),
            "telegram_enabled": .bool(config.notifyTelegram),
            "cameras": .array(try config.cameras.map { cam in
                .object([
                    "name": .string(cam.name), "serial": .string(cam.serial), "channel": .int(cam.channel),
                    "enabled": .bool(cam.enabled), "door": .bool(cam.door), "door_description": .string(cam.doorDescription),
                    "snapshot_seconds": .opt(cam.snapshotSeconds),
                    "effective_snapshot_seconds": .int(cam.snapshotInterval(config.schedule)),
                    "auto_playback": .bool(cam.autoPlayback), "model": try state.camera(serial: cam.serial)["model"] ?? .null,
                ])
            }),
            "secrets": .object([
                "ezviz_app_key": mark("EZVIZ_APP_KEY"),
                "ezviz_app_key_tail": filled("EZVIZ_APP_KEY") ? .string(Redactor.tail(env["EZVIZ_APP_KEY"]!)) : .null,
                "ezviz_app_secret": mark("EZVIZ_APP_SECRET"),
                "ezviz_api_base": filled("EZVIZ_API_BASE") ? .string(env["EZVIZ_API_BASE"]!) : .null,
                "telegram_bot_token": mark("TELEGRAM_BOT_TOKEN"),
                "telegram_chat_id": mark("TELEGRAM_CHAT_ID"),
            ]),
        ]
    }

    /// `test-connection`: xin token trong bộ nhớ rồi hỏi danh sách camera của tài khoản.
    public static func testConnection(project: String, http: HTTPTransport = SystemHTTP()) async -> [String: JSONValue] {
        do {
            let secrets = try Secrets.load(project: project)
            let devices = try await EzvizClient(secrets: secrets, http: http).devices()
            return [
                "ok": .bool(true),
                "api_base": .string(secrets.apiBase),
                "cameras": .array(devices.map {
                    .object(["serial": .string($0.serial), "name": .string($0.name), "model": .string($0.model),
                             "online": .bool($0.online), "encrypted": .bool($0.encrypted)])
                }),
            ]
        } catch let error as NetworkError {
            return ["ok": .bool(false), "error": .string(Redactor.redact("không kết nối được EZVIZ: \(error)"))]
        } catch {
            return ["ok": .bool(false), "error": .string(Redactor.redact("\(error)"))]
        }
    }
}
