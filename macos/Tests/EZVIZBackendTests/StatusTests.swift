import SQLite3
import XCTest
@testable import EZVIZBackend

final class StatusTests: XCTestCase {
    private let toml = """
    [playback]
    auto = true
    [[cameras]]
    name = "C6N"
    serial = "SERIALC6N"
    door = true
    [[cameras]]
    name = "H3C"
    serial = "SERIALH3C"
    snapshot_seconds = 300
    """

    private func at(_ text: String) -> Date { ShopTime.parse("2026-12-27T\(text)+07:00")! }

    private func execute(_ project: TempProject, _ sql: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(project.path + "/state.db", &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        sqlite3_close(db)
    }

    /// Mọi file dưới thư mục cùng kích thước và giờ sửa.
    private func listing(_ project: TempProject) -> [String: String] {
        var out: [String: String] = [:]
        for name in FileManager.default.enumerator(atPath: project.path)! {
            var info = stat()
            lstat(project.path + "/\(name)", &info)
            out["\(name)"] = "\(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) \(info.st_mode)"
        }
        return out
    }

    private func build(_ project: TempProject, now: Date) throws -> JSONValue {
        let config = try Config.load(project: project.path)
        let state = try StateReader(path: project.path + "/state.db")
        return .object(try StatusBuilder(config: config, state: state, now: now).snapshot())
    }

    func testWithoutStateOrDataNothingIsCreated() throws {
        let project = try TempProject()
        try project.write("config.toml", toml)
        let before = listing(project)
        let s = try build(project, now: at("12:00:00"))
        XCTAssertEqual(s["mode"], .string("business_hours"))
        XCTAssertEqual(s["storage_bytes"], .int(0))
        XCTAssertEqual(s["cameras"]?.array?[0]["online"], .null)
        XCTAssertEqual(s["cameras"]?.array?[0]["sd"], .string("chưa kiểm tra"))
        XCTAssertEqual(listing(project), before)
    }

    func testCountsAndLastLinePerIdWins() throws {
        let project = try TempProject()
        try project.write("config.toml", toml)
        try project.write("data/snapshots/C6N/2026-12-27_08-00-00.jpg", "abc")
        try project.write("data/snapshots/C6N/2026-12-27_09-00-00_2.jpg", "abc")
        try project.write("data/snapshots/C6N/2026-12-24_08-00-00.jpg", "abc")
        try project.write("data/snapshots/C6N/2026-02-30_08-00-00.jpg", "abc")
        try project.write("data/snapshots/C6N/la.jpg", "abc")
        try project.write("data/playback/H3C/2026-12-22/H3C_20261222_060000-060500_partial.mp4", "abcd")
        try project.write("data/playback/H3C/2026-12-27/.download-1/H3C_20261227_060000-060500.mp4", "abcd")
        try project.write("data/events.jsonl", """
        {"id":"a","date":"2026-12-27","type":"scheduled","image_status":"ok"}
        {"id":"b","date":"2026-12-27","type":"scheduled","image_status":"ok"}
        {"id":"b","date":"2026-12-27","type":"scheduled","image_status":"missing"}
        {"id":"c","date":"2026-12-27","type":"event","window":"customer_count","abnormal":true}
        {"id":"d","date":"2026-12-26","type":"event","note":"2026-12-27"}
        {"id":"e","date":"2026-12-27","type":"eve
        """)
        let s = try build(project, now: at("14:00:00"))
        XCTAssertEqual(s["mode"], .string("after_hours"))
        XCTAssertEqual(s["today"], .object(["date": .string("2026-12-27"), "snapshots": .int(1), "events": .int(1),
                                            "business_events": .int(1), "clips": .int(0), "abnormal": .int(1)]))
        XCTAssertEqual(s["media"], .object([
            "snapshots_today": .int(2), "snapshots_total": .int(3), "snapshots_delete_tomorrow": .int(1),
            "playback_today": .int(0), "playback_total": .int(1), "playback_delete_tomorrow": .int(1),
            "delete_date": .string("2026-12-24"), "delete_days": .strings(["2026-12-22", "2026-12-24"]),
        ]))
        let cam = try XCTUnwrap(s["cameras"]?.array?[0])
        XCTAssertEqual(cam["last_capture_image"], .string("snapshots/C6N/la.jpg"))
        XCTAssertEqual(cam["last_capture_at"], .null)
    }

    func testReadsStateWithoutTouchingIt() throws {
        let project = try TempProject()
        try project.write("config.toml", toml)
        try execute(project, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE camera_state (serial TEXT PRIMARY KEY, online INTEGER, disk_num INTEGER, disk_state TEXT, disk_ok INTEGER);
        INSERT INTO camera_state VALUES ('SERIALC6N', 1, 1, '0', 1), ('SERIALH3C', 0, 1, '2-', 0);
        CREATE TABLE checkpoint (serial TEXT, last_poll_at TEXT);
        INSERT INTO checkpoint VALUES ('SERIALC6N', '2026-12-27T07:00:01+07:00');
        CREATE TABLE closed_day (date TEXT PRIMARY KEY);
        INSERT INTO closed_day VALUES ('2026-12-26'), ('2026-12-27'), ('2026-12-28');
        CREATE TABLE playback_job (date TEXT, camera TEXT, window_start TEXT, window_end TEXT, status TEXT, next_attempt_at TEXT,
            segments_total INTEGER, segments_ok INTEGER, new_files INTEGER, missing TEXT, message TEXT, finished_at TEXT);
        INSERT INTO playback_job VALUES
            ('2026-12-27','H3C','06:00','06:30','partial',NULL,6,4,4,
             '[["2026-12-27T06:10:00+07:00","2026-12-27T06:15:00+07:00"],["2026-12-27T06:15:00+07:00","2026-12-27T06:20:30+07:00"]]',
             'x','2026-12-27T06:40:00+07:00'),
            ('2026-12-27','H3C','06:30','07:00','pending','2026-12-27T07:10:00+07:00',0,0,0,'[]','chờ',NULL);
        """)
        let before = listing(project)
        let s = try build(project, now: at("07:00:00"))
        XCTAssertEqual(listing(project), before, "bản chỉ đọc không được tạo hay đổi file nào")
        XCTAssertEqual(s["closed_today"], .bool(true))
        XCTAssertEqual(s["mode"], .string("after_hours"))
        XCTAssertEqual(s["closed_days"], .strings(["2026-12-27", "2026-12-28"]))
        XCTAssertEqual(s["last_sync_at"], .string("2026-12-27T07:00:01+07:00"))
        let cams = try XCTUnwrap(s["cameras"]?.array)
        XCTAssertEqual(cams[0]["online"], .bool(true))
        XCTAssertEqual(cams[0]["model"], .null, "DB cũ thiếu cột model")
        XCTAssertEqual(cams[1]["sd"], .string("lỗi: chưa format"))
        let auto = try XCTUnwrap(cams[1]["auto_playback"])
        XCTAssertEqual(auto["next_run_at"], .string("2026-12-29T06:30:08+07:00"))
        XCTAssertEqual(auto["gaps_today"], .strings(["06:10–06:20:30"]))
        XCTAssertEqual(auto["queued"], .int(1))
        XCTAssertEqual(auto["waiting_reason"], .string("chờ"))
        XCTAssertEqual(auto["last"]?["window"], .string("06:00–06:30"))
        XCTAssertEqual(auto["today_windows"], .int(15))
    }

    func testReadsWhileAnotherProcessIsWriting() throws {
        let project = try TempProject()
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(project.path + "/state.db", &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        sqlite3_exec(writer, "PRAGMA journal_mode=WAL; CREATE TABLE checkpoint (last_poll_at TEXT); INSERT INTO checkpoint VALUES ('cũ');", nil, nil, nil)
        XCTAssertEqual(sqlite3_exec(writer, "BEGIN IMMEDIATE; UPDATE checkpoint SET last_poll_at = 'mới';", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try StateReader(path: project.path + "/state.db").latestPollAt(), "cũ")
        XCTAssertEqual(sqlite3_exec(writer, "COMMIT;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try StateReader(path: project.path + "/state.db").latestPollAt(), "mới")
    }

    func testLockHolder() throws {
        let project = try TempProject()
        try project.write("run.lock", "4821")
        let path = project.path + "/run.lock"
        XCTAssertFalse(MonitorLock.holder(path).running)
        let fd = open(path, O_RDWR)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(MonitorLock.holder(path).running)
        XCTAssertEqual(MonitorLock.holder(path).pid, 4821)
    }
}
