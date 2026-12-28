import Foundation

/// Gỡ LaunchAgent của bản 001 để nó không tranh chạy với app (002 FR-108). Không đụng `.env`, `config.toml`, `data/`.
public struct LaunchAgent {
    static let label = "com.local.ezviz-monitor"
    typealias Runner = ([String]) -> (code: Int32, output: String)

    let home: String
    let launchctl: Runner
    var pause: () -> Void = { usleep(200_000) }

    public init() { self.init(home: NSHomeDirectory(), launchctl: Self.run) }
    init(home: String, launchctl: @escaping Runner) { self.home = home; self.launchctl = launchctl }

    private var plist: String { "\(home)/Library/LaunchAgents/\(Self.label).plist" }
    private var helper: String { home + "/Applications/EZVIZ Monitor.app" }
    private var target: String { "gui/\(getuid())/\(Self.label)" }
    private var loaded: Bool { launchctl(["print", target]).code == 0 }

    private static func run(_ arguments: [String]) -> (code: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Chỉ đúng app phụ do bản 001 tạo (mở thư mục dữ liệu), không phải app thật cùng tên.
    private var isHelper: Bool {
        guard let info = NSDictionary(contentsOfFile: helper + "/Contents/Info.plist"),
              let data = FileManager.default.contents(atPath: helper + "/Contents/MacOS/ezviz-monitor"), data.count < 512 else { return false }
        let script = String(decoding: data, as: UTF8.self)
        return info["CFBundleIdentifier"] as? String == Self.label && info["CFBundleExecutable"] as? String == "ezviz-monitor"
            && script.hasPrefix("#!/bin/sh") && script.contains("/usr/bin/open")
    }

    /// `migrate-launchagent --check`
    public func status() -> [String: JSONValue] {
        let state = launchctl(["print", target])
        return ["installed": .bool(FileManager.default.fileExists(atPath: plist)), "loaded": .bool(state.code == 0),
                "running": .bool(state.code == 0 && state.output.contains("state = running")), "helper_app": .bool(isHelper)]
    }

    public func migrate(backupDir: String) throws -> [String: JSONValue] {
        var result: [String: JSONValue] = ["ok": .bool(true), "stopped": .bool(false), "backup": .null, "helper_app_removed": .bool(false)]
        if loaded {
            _ = launchctl(["bootout", target])
            for _ in 0..<50 where loaded { pause() }
            if loaded {
                result["ok"] = .bool(false)
                result["error"] = .string("launchctl chưa gỡ được LaunchAgent; thử lại hoặc đăng xuất rồi đăng nhập lại")
                return result
            }
            result["stopped"] = .bool(true)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: plist) {
            try fm.createDirectory(atPath: backupDir, withIntermediateDirectories: true)
            let time = DateFormatter()
            time.locale = Locale(identifier: "en_US_POSIX")
            time.dateFormat = "yyyyMMdd-HHmmss"
            let backup = "\(backupDir)/\(Self.label).\(time.string(from: Date())).plist.bak"
            try fm.moveItem(atPath: plist, toPath: backup)
            result["backup"] = .string(backup)
        }
        if isHelper {
            try fm.removeItem(atPath: helper)
            result["helper_app_removed"] = .bool(true)
        }
        return result
    }
}
