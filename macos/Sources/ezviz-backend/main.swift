import EZVIZBackend
import Foundation

// Backend Swift (specs/100-swift-backend/contracts/backend-cli.md). App chưa dùng tới bước 4.

func say(_ text: String) { FileHandle.standardError.write(Data((Redactor.redact(text) + "\n").utf8)) }

func output(_ object: [String: JSONValue]) {
    FileHandle.standardOutput.write(JSONValue.object(object).data(pretty: true) + Data("\n".utf8))
}

/// In kết quả có trường `ok`, trả về mã thoát.
func finish(_ result: [String: JSONValue]) -> Int32 {
    output(result)
    return result["ok"] == .bool(true) ? ExitCode.ok : ExitCode.error
}

func settingsSet(_ project: String) throws -> Int32 {
    do {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let changes = input.isEmpty ? .object([:]) : try? JSONValue.parse(input) else {
            throw SettingsError(field: "settings", message: "đầu vào không phải JSON")
        }
        output(["ok": .bool(true), "changed": .strings(try SettingsWriter.apply(changes, project: project))])
        return ExitCode.ok
    } catch let error as SettingsError {
        output(["ok": .bool(false), "field": .string(error.field), "error": .string(error.message)])
        return ExitCode.config
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let paths = Paths.fromEnvironment()

do {
    switch arguments {
    case ["serve"]:
        exit(await ServeProcess.run(paths: paths))
    case ["status", "--json"]:
        let config = try Config.load(project: paths.project)
        let lock = MonitorLock.holder(paths.lock)
        output(try StatusBuilder(config: config, state: StateReader(path: paths.stateDB)).status(monitoringPID: lock.pid, running: lock.running))
    case ["settings", "get"]:
        output(try SettingsReport.settings(paths: paths, state: StateReader(path: paths.stateDB)))
    case ["settings", "set"]:
        exit(try settingsSet(paths.project))
    case ["test-connection"]:
        exit(finish(await SettingsReport.testConnection(project: paths.project)))
    case ["telegram-link"]:
        exit(finish(await SettingsWriter.linkTelegram(project: paths.project)))
    case ["migrate-launchagent", "--check"]:
        output(LaunchAgent().status())
    case ["migrate-launchagent"]:
        exit(finish(try LaunchAgent().migrate(backupDir: paths.stateDir + "/migrated")))
    case _ where arguments.first == "playback":
        guard let code = await ManualPlayback.run(arguments: Array(arguments.dropFirst()), paths: paths) else {
            say("✘ Cách dùng: playback <camera> <YYYY-MM-DD> <HH:MM:SS> <HH:MM:SS> [--ipc]")
            exit(ExitCode.config)
        }
        exit(code)
    default:
        say("✘ Lệnh chưa có trong bản Swift: \(arguments.joined(separator: " ")). Đang có: serve, status --json, settings get, settings set, "
            + "playback, test-connection, telegram-link, migrate-launchagent [--check].")
        exit(ExitCode.error)
    }
} catch let error as ConfigError {
    say("✘ Cấu hình: \(error)")
    exit(ExitCode.config)
} catch {
    say("✘ \(error)")
    exit(ExitCode.error)
}
