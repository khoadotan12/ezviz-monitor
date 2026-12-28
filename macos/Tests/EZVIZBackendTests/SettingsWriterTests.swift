import XCTest
@testable import EZVIZBackend

/// Theo test_settings_io, test_migrations_005, test_migrate.
final class SettingsWriterTests: XCTestCase {
    private let toml = """
    # Cấu hình quán
    data_dir = "data"   # nơi lưu
    [schedule]
    open_start = "06:00"
    open_end = "12:00"  # giờ đóng cửa

    [notify]
    macos = true

    # camera
    [[cameras]]
    name = "C6N"
    serial = "S1"
    door = true

    [[cameras]]
    name = "H3C"
    serial = "S2"

    """

    private func project() throws -> TempProject {
        let p = try TempProject()
        try p.write("config.toml", toml)
        try p.write(".env", "# khoá\nEZVIZ_APP_KEY=a\nTELEGRAM_BOT_TOKEN=\n")
        return p
    }
    private func read(_ p: TempProject, _ name: String) throws -> String { try String(contentsOfFile: p.path + "/" + name, encoding: .utf8) }

    func testChangesKeepCommentsAndOtherLines() throws {
        let p = try project()
        let changed = try SettingsWriter.apply(.object(["open_end": .string("13:30"), "telegram_enabled": .bool(false), "retention_days": .int(20)]), project: p.path)
        XCTAssertEqual(changed, ["config.toml"])
        let text = try read(p, "config.toml")
        XCTAssertEqual(text, toml.replacingOccurrences(of: "\"12:00\"  #", with: "\"13:30\"  #")
            .replacingOccurrences(of: "# camera\n", with: "# camera\ntelegram = false\n")
            .replacingOccurrences(of: "# nơi lưu\n", with: "# nơi lưu\nretention_days = 20\n"))
        XCTAssertEqual(try SettingsWriter.apply(.object(["open_end": .string("13:30")]), project: p.path), [])
    }

    func testCamerasAreReplacedInPlace() throws {
        let p = try project()
        _ = try SettingsWriter.apply(.object(["cameras": .array([
            .object(["name": .string("C6N"), "serial": .string("S1"), "door": .bool(true), "enabled": .bool(true), "channel": .int(1)]),
            .object(["name": .string("H3C"), "serial": .string("S2"), "enabled": .bool(false), "snapshot_seconds": .int(300), "auto_playback": .bool(false)]),
        ])]), project: p.path)
        let c = try Config.load(project: p.path)
        XCTAssertEqual(c.cameras.map(\.enabled), [true, false])
        XCTAssertTrue(try read(p, "config.toml").hasPrefix("# Cấu hình quán\n"))
        XCTAssertFalse(try read(p, "config.toml").contains("enabled = true"))
    }

    func testInvalidChangesWriteNothing() throws {
        let p = try project()
        let cases: [(JSONValue, String)] = [
            (.object(["open_end": .string("05:00")]), "schedule.open_start"), (.object(["lạ": .int(1)]), "lạ"), (.array([]), "settings"),
            (.object(["cameras": .array([])]), "cameras"), (.object(["open_end": .string("13:30"), "telegram_bot_token": .string("sai")]), "telegram_bot_token"),
        ]
        for (change, field) in cases {
            XCTAssertThrowsError(try SettingsWriter.apply(change, project: p.path)) { XCTAssertEqual(($0 as? SettingsError)?.field, field) }
        }
        XCTAssertEqual(try read(p, "config.toml"), toml)
    }

    func testTokenGoesToEnvWithPrivateMode() throws {
        let p = try project(), token = "123456:" + String(repeating: "x", count: 24)
        XCTAssertEqual(try SettingsWriter.apply(.object(["telegram_bot_token": .string(token)]), project: p.path), [".env"])
        XCTAssertEqual(try read(p, ".env"), "# khoá\nEZVIZ_APP_KEY=a\nTELEGRAM_BOT_TOKEN=\(token)\n")
        var info = stat()
        stat(p.path + "/.env", &info)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        _ = try SettingsWriter.apply(.object(["telegram_bot_token": .string("")]), project: p.path)
        XCTAssertEqual(try read(p, ".env"), "# khoá\nEZVIZ_APP_KEY=a\nTELEGRAM_BOT_TOKEN=\nTELEGRAM_CHAT_ID=\n")
    }

    func testMigration005RunsOnce() throws {
        let p = try project(), state = try StateStore(path: p.path + "/state.db", today: "2026-12-15")
        defer { state.close() }
        XCTAssertEqual(try SettingsWriter.migrate(project: p.path, state: state, now: Date()),
                       ["schedule.open_end 12:00 → 13:30", "H3C.snapshot_seconds = 300"])
        let c = try Config.load(project: p.path)
        XCTAssertEqual([c.schedule.openEnd, c.cameras[1].snapshotInterval(c.schedule)], [810, 300])
        _ = try SettingsWriter.apply(.object(["open_end": .string("12:00")]), project: p.path)
        XCTAssertEqual(try SettingsWriter.migrate(project: p.path, state: state, now: Date()), [])
        XCTAssertEqual(try Config.load(project: p.path).schedule.openEnd, 720)
    }

    func testWindowsLineEndingsSurvive() throws {
        let out = try TomlEdit.set("a = 1\r\nb = 2\r\n[t]\r\nc = 3\r\n", table: "t", key: "c", to: .int(4))
        XCTAssertEqual(out, "a = 1\r\nb = 2\r\n[t]\r\nc = 4\r\n")
    }

    func testHeadersAndNamesWithCommentsAreFound() throws {
        XCTAssertEqual(try TomlEdit.set("[t]  # bảng t\nc = 3\n", table: "t", key: "c", to: .bool(false)), "[t]  # bảng t\nc = false\n")
        XCTAssertEqual(TomlEdit.addToCamera("[[cameras]]  # ngoài\nname = \"H3C\"  # trước quán\n\n[x]\n", name: "H3C", key: "k", value: "1"),
                       "[[cameras]]  # ngoài\nname = \"H3C\"  # trước quán\nk = 1\n\n[x]\n")
        XCTAssertThrowsError(try TomlEdit.set("", table: nil, key: "a", to: .double(1.5))) { XCTAssertEqual("\($0)", "value: kiểu không hỗ trợ: float") }
    }

    func testLaunchAgentMigration() throws {
        let p = try TempProject()
        try p.write("Library/LaunchAgents/com.local.ezviz-monitor.plist", "<plist/>")
        try p.write("Applications/EZVIZ Monitor.app/Contents/MacOS/EZVIZMonitor", "app thật")
        var loaded = true, calls: [String] = []
        let agent = LaunchAgent(home: p.path, launchctl: { args in
            calls.append(args[0])
            if args[0] == "bootout" { loaded = false }
            return (loaded ? 0 : 113, loaded ? "state = running" : "")
        })
        XCTAssertEqual(agent.status(), ["installed": .bool(true), "loaded": .bool(true), "running": .bool(true), "helper_app": .bool(false)])
        XCTAssertFalse(calls.contains("bootout"))
        let r = try agent.migrate(backupDir: p.path + "/backup")
        XCTAssertEqual([r["ok"], r["stopped"], r["helper_app_removed"]], [.bool(true), .bool(true), .bool(false)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: r["backup"]!.string!))
        XCTAssertTrue(FileManager.default.fileExists(atPath: p.path + "/Applications/EZVIZ Monitor.app"))
        XCTAssertEqual(agent.status()["installed"], .bool(false))
    }
}
