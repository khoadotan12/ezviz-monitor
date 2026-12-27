import Foundation

public struct Paths: Sendable {
    public var project: String
    public var stateDir: String
    public var logDir: String
    public var stateDB: String { stateDir + "/state.db" }
    public var lock: String { stateDir + "/run.lock" }

    public init(project: String, stateDir: String, logDir: String) {
        self.project = project
        self.stateDir = stateDir
        self.logDir = logDir
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Paths {
        func value(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : expandHome($0) } }
        let home = NSHomeDirectory()
        return Paths(
            project: resolve(value("EZVIZ_MONITOR_PROJECT_DIR") ?? FileManager.default.currentDirectoryPath),
            stateDir: value("EZVIZ_MONITOR_STATE_DIR") ?? home + "/Library/Application Support/ezviz-monitor",
            logDir: value("EZVIZ_MONITOR_LOG_DIR") ?? home + "/Library/Logs/ezviz-monitor"
        )
    }

    public static func expandHome(_ path: String) -> String {
        path == "~" || path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
    }

    /// Đường dẫn tuyệt đối đã bỏ symlink và "..", kể cả khi phần cuối chưa tồn tại (như `Path.resolve()` của Python).
    /// Không dùng `resolvingSymlinksInPath` vì hàm đó tự bỏ tiền tố /private.
    public static func resolve(_ path: String) -> String {
        let full = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
        var current = "/"
        for part in full.split(separator: "/") where part != "." {
            if part == ".." {
                current = (current as NSString).deletingLastPathComponent
                continue
            }
            let next = current == "/" ? "/\(part)" : "\(current)/\(part)"
            if let real = realpath(next, nil) {
                current = String(cString: real)
                free(real)
            } else {
                current = next
            }
        }
        return current
    }
}
