import EZVIZBackend
import Foundation

// Backend Swift, bước 1: các lệnh chỉ đọc (specs/100-swift-backend/contracts/backend-cli.md).

func say(_ text: String) { FileHandle.standardError.write(Data((Redactor.redact(text) + "\n").utf8)) }

func output(_ object: [String: JSONValue]) {
    FileHandle.standardOutput.write(JSONValue.object(object).data(pretty: true) + Data("\n".utf8))
}

let arguments = Array(CommandLine.arguments.dropFirst())
let paths = Paths.fromEnvironment()

do {
    switch arguments {
    case ["status", "--json"]:
        let config = try Config.load(project: paths.project)
        let lock = MonitorLock.holder(paths.lock)
        output(try StatusBuilder(config: config, state: StateReader(path: paths.stateDB)).status(monitoringPID: lock.pid, running: lock.running))
    case ["settings", "get"]:
        output(try SettingsReport.settings(paths: paths, state: StateReader(path: paths.stateDB)))
    case ["test-connection"]:
        let result = await SettingsReport.testConnection(project: paths.project)
        output(result)
        exit(result["ok"] == .bool(true) ? 0 : 1)
    default:
        say("✘ Lệnh chưa có trong bản Swift: \(arguments.joined(separator: " ")). Đang có: status --json, settings get, test-connection.")
        exit(1)
    }
} catch let error as ConfigError {
    say("✘ Cấu hình: \(error)")
    exit(2)
} catch {
    say("✘ \(error)")
    exit(1)
}
