import Foundation
import SQLite3

/// State DB mở để ghi: cùng bảng, cùng cột với `store/state.py` nên quay lại bản 1.0.x vẫn chạy (100 FR-S01, FR-S15).
final class StateStore: StateQuery, @unchecked Sendable {
    /// Cùng nội dung với SCHEMA của bản Python; tests/unit/test_shared_schema.py so hai bản.
    static let schema = """
    CREATE TABLE IF NOT EXISTS token (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        access_token TEXT NOT NULL,
        area_domain TEXT NOT NULL,
        expire_at_ms INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS camera_state (
        serial TEXT PRIMARY KEY,
        name TEXT,
        online INTEGER,
        last_online_at TEXT,
        disk_num INTEGER,
        disk_state TEXT,
        disk_ok INTEGER,
        last_sd_check_at TEXT,
        missing_from_account INTEGER NOT NULL DEFAULT 0,
        encrypted INTEGER,
        model TEXT,
        last_capture_at TEXT,
        last_capture_image TEXT,
        last_capture_error TEXT
    );
    CREATE TABLE IF NOT EXISTS checkpoint (
        serial TEXT PRIMARY KEY,
        last_alarm_time_ms INTEGER,
        last_poll_at TEXT
    );
    CREATE TABLE IF NOT EXISTS seen_alarm (
        alarm_id TEXT PRIMARY KEY,
        serial TEXT NOT NULL,
        alarm_time_ms INTEGER NOT NULL,
        record_id TEXT NOT NULL,
        image_status TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS seen_alarm_retry ON seen_alarm (image_status, alarm_time_ms);
    CREATE TABLE IF NOT EXISTS outbox (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        next_attempt_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending'
    );
    CREATE TABLE IF NOT EXISTS day_job (
        date TEXT NOT NULL,
        camera TEXT NOT NULL,
        clips_status TEXT NOT NULL DEFAULT 'pending',
        clips_total INTEGER NOT NULL DEFAULT 0,
        clips_done INTEGER NOT NULL DEFAULT 0,
        fallback_reason TEXT,
        summary_sent_at TEXT,
        coverage_written INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0,
        next_attempt_at TEXT,
        PRIMARY KEY (date, camera)
    );
    CREATE TABLE IF NOT EXISTS meta (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        first_run_date TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS migrations (
        name TEXT PRIMARY KEY,
        applied_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS closed_day (
        date TEXT PRIMARY KEY,
        closed_at TEXT,
        videos_cleared INTEGER NOT NULL DEFAULT 0,
        photos_cleared INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS playback_job (
        date TEXT NOT NULL,
        camera TEXT NOT NULL,
        window_start TEXT NOT NULL,
        window_end TEXT NOT NULL,
        batch_id TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        attempts INTEGER NOT NULL DEFAULT 0,
        deferrals INTEGER NOT NULL DEFAULT 0,
        next_attempt_at TEXT,
        segments_total INTEGER NOT NULL DEFAULT 0,
        segments_ok INTEGER NOT NULL DEFAULT 0,
        new_files INTEGER NOT NULL DEFAULT 0,
        missing TEXT NOT NULL DEFAULT '[]',
        message TEXT,
        finished_at TEXT,
        PRIMARY KEY (date, camera, window_start)
    );
    CREATE INDEX IF NOT EXISTS playback_job_status ON playback_job (status, next_attempt_at);
    CREATE TABLE IF NOT EXISTS playback_batch (
        id TEXT PRIMARY KEY,
        date TEXT NOT NULL,
        kind TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'open',
        created_at TEXT NOT NULL,
        closed_at TEXT
    );
    """
    /// Cột thêm sau này, cho DB tạo từ version cũ.
    private static let added = [
        ("camera_state", "model", "TEXT"), ("camera_state", "last_capture_at", "TEXT"),
        ("camera_state", "last_capture_image", "TEXT"), ("camera_state", "last_capture_error", "TEXT"),
        ("meta", "last_media_cleanup", "TEXT"), ("closed_day", "closed_at", "TEXT"),
        ("closed_day", "videos_cleared", "INTEGER NOT NULL DEFAULT 0"),
        ("closed_day", "photos_cleared", "INTEGER NOT NULL DEFAULT 0"),
    ]

    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(path: String, today: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Chứa token: tạo file với quyền 0600 trước khi SQLite mở.
        let fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
        if fd >= 0 { Darwin.close(fd) }
        chmod(path, 0o600)
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 5000)
        try script("PRAGMA journal_mode=WAL")
        try script(Self.schema)
        for (table, column, kind) in Self.added
        where !(try rows("PRAGMA table_info(\(table))", []).contains { $0["name"]?.string == column }) {
            try script("ALTER TABLE \(table) ADD COLUMN \(column) \(kind)")
        }
        try exec("INSERT OR IGNORE INTO meta (id, first_run_date) VALUES (1, ?)", [.string(today)])
    }

    deinit { close() }

    func close() {
        lock.withLock {
            sqlite3_close_v2(db)
            db = nil
        }
    }

    private func failure() -> StateError {
        StateError(description: "Lỗi cơ sở dữ liệu trạng thái: " + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "đã đóng"))
    }

    private func script(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    func rows(_ sql: String, _ params: [JSONValue]) throws -> [Row] {
        try lock.withLock {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard db != nil, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw failure() }
            SQLite.bind(stmt, params)
            guard let out = SQLite.fetch(stmt) else { throw failure() }
            return out
        }
    }

    /// Trả về số dòng bị đổi.
    @discardableResult
    func exec(_ sql: String, _ params: [JSONValue] = []) throws -> Int {
        try lock.withLock {
            _ = try rows(sql, params)
            return Int(sqlite3_changes(db))
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try lock.withLock {
            try script("BEGIN IMMEDIATE")
            do {
                try body()
                try script("COMMIT")
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    private func update(_ table: String, _ fields: Row, where condition: String, _ params: [JSONValue]) throws {
        let keys = fields.keys.sorted()
        guard !keys.isEmpty else { return }
        try exec("UPDATE \(table) SET \(keys.map { "\($0) = ?" }.joined(separator: ", ")) WHERE \(condition)",
                 keys.map { fields[$0]! } + params)
    }

    // MARK: meta, migrations

    func firstRunDate() throws -> String { try rows("SELECT first_run_date FROM meta WHERE id = 1", []).first?["first_run_date"]?.string ?? "" }

    /// Ngày gần nhất đã hỏi và nhận trả lời về dọn dữ liệu cũ.
    func lastMediaCleanup() throws -> String? { try rows("SELECT last_media_cleanup FROM meta WHERE id = 1", []).first?["last_media_cleanup"]?.string }
    func setLastMediaCleanup(_ day: String) throws { try exec("UPDATE meta SET last_media_cleanup = ? WHERE id = 1", [.string(day)]) }

    func migrationApplied(_ name: String) throws -> Bool { try !rows("SELECT 1 AS x FROM migrations WHERE name = ?", [.string(name)]).isEmpty }
    func markMigration(_ name: String, at: String) throws {
        try exec("INSERT OR IGNORE INTO migrations (name, applied_at) VALUES (?, ?)", [.string(name), .string(at)])
    }

    // MARK: ngày nghỉ (010)

    func isClosedDay(_ day: String) throws -> Bool { try !rows("SELECT 1 AS x FROM closed_day WHERE date = ?", [.string(day)]).isEmpty }

    /// Ngày nghỉ chưa dọn ảnh hoặc video. Không rõ đặt nghỉ lúc nào thì không dọn.
    func closedDaysToClear(until day: String) throws -> [(day: String, closedAt: String)] {
        try rows("SELECT date, closed_at FROM closed_day WHERE (videos_cleared = 0 OR photos_cleared = 0) "
                 + "AND closed_at IS NOT NULL AND date <= ? ORDER BY date", [.string(day)])
            .map { ($0["date"]?.string ?? "", $0["closed_at"]?.string ?? "") }
    }

    /// Quên cả các khung đã tải, để mở cửa lại thì tải lại được từ thẻ nhớ.
    func markClosedDayCleared(_ day: String) throws {
        try transaction {
            try exec("UPDATE closed_day SET videos_cleared = 1, photos_cleared = 1 WHERE date = ?", [.string(day)])
            try exec("DELETE FROM playback_job WHERE date = ?", [.string(day)])
        }
    }

    func setClosedDays(_ days: [String], closed: Bool, at: String) throws {
        try transaction {
            for day in days {
                if closed {
                    try exec("INSERT OR IGNORE INTO closed_day (date, closed_at) VALUES (?, ?)", [.string(day), .string(at)])
                } else {
                    try exec("DELETE FROM closed_day WHERE date = ?", [.string(day)])
                }
            }
        }
    }

    // MARK: camera, checkpoint, sự kiện đã thấy

    func updateCamera(_ serial: String, _ fields: Row) throws {
        try exec("INSERT OR IGNORE INTO camera_state (serial) VALUES (?)", [.string(serial)])
        try update("camera_state", fields, where: "serial = ?", [.string(serial)])
    }

    func checkpoint(_ serial: String) throws -> (lastAlarmMS: Int?, lastPollAt: String?) {
        let row = try rows("SELECT last_alarm_time_ms, last_poll_at FROM checkpoint WHERE serial = ?", [.string(serial)]).first
        return (row?["last_alarm_time_ms"]?.looseInt, row?["last_poll_at"]?.string)
    }

    func setLastPoll(_ serial: String, at: String) throws {
        try exec("INSERT INTO checkpoint (serial, last_poll_at) VALUES (?, ?) "
                 + "ON CONFLICT(serial) DO UPDATE SET last_poll_at = excluded.last_poll_at", [.string(serial), .string(at)])
    }

    func isSeen(_ alarmID: String) throws -> Bool { try !rows("SELECT 1 AS x FROM seen_alarm WHERE alarm_id = ?", [.string(alarmID)]).isEmpty }

    /// Bước cuối của thứ tự an toàn: đánh dấu đã thấy và dời checkpoint trong một transaction.
    func recordSeen(alarmID: String, serial: String, timeMS: Int, recordID: String, imageStatus: String) throws {
        try transaction {
            try exec("INSERT OR IGNORE INTO seen_alarm (alarm_id, serial, alarm_time_ms, record_id, image_status) VALUES (?, ?, ?, ?, ?)",
                     [.string(alarmID), .string(serial), .int(timeMS), .string(recordID), .string(imageStatus)])
            try exec("INSERT INTO checkpoint (serial, last_alarm_time_ms) VALUES (?, ?) ON CONFLICT(serial) DO UPDATE SET "
                     + "last_alarm_time_ms = MAX(COALESCE(checkpoint.last_alarm_time_ms, 0), excluded.last_alarm_time_ms)",
                     [.string(serial), .int(timeMS)])
        }
    }

    func setImageStatus(_ alarmID: String, _ status: String) throws {
        try exec("UPDATE seen_alarm SET image_status = ? WHERE alarm_id = ?", [.string(status), .string(alarmID)])
    }

    /// Ảnh chưa tải được, không gồm ảnh bị mã hoá.
    func retryCandidates(sinceMS: Int) throws -> [Row] {
        try rows("SELECT * FROM seen_alarm WHERE image_status IN ('missing', 'failed') AND alarm_time_ms >= ? ORDER BY alarm_time_ms", [.int(sinceMS)])
    }

    // MARK: hàng đợi Telegram

    func outboxAdd(kind: String, payload: JSONValue, nextAttempt: String) throws {
        try exec("INSERT INTO outbox (kind, payload, attempts, next_attempt_at, status) VALUES (?, ?, 0, ?, 'pending')",
                 [.string(kind), .string(JSONLine.encode(payload)), .string(nextAttempt)])
    }

    func outbox(status: String, dueBy: String? = nil) throws -> [(id: Int, attempts: Int, payload: JSONValue)] {
        let due = dueBy == nil ? "" : " AND next_attempt_at <= ?"
        return try rows("SELECT * FROM outbox WHERE status = ?\(due) ORDER BY id", [.string(status)] + (dueBy.map { [.string($0)] } ?? []))
            .map { ($0["id"]?.looseInt ?? 0, $0["attempts"]?.looseInt ?? 0,
                    (try? JSONValue.parse(Data(($0["payload"]?.string ?? "").utf8))) ?? .object([:])) }
    }

    func outboxUpdate(_ id: Int, attempts: Int, nextAttempt: String, status: String) throws {
        try exec("UPDATE outbox SET attempts = ?, next_attempt_at = ?, status = ? WHERE id = ?",
                 [.int(attempts), .string(nextAttempt), .string(status), .int(id)])
    }

    func outboxDelete(_ ids: [Int]) throws { for id in ids { try exec("DELETE FROM outbox WHERE id = ?", [.int(id)]) } }
    func outboxPurgeSent() throws { try exec("DELETE FROM outbox WHERE status = 'sent'") }

    // MARK: hàng đợi tự tải video (005)

    /// Tạo một lượt gồm các khung; khung đã có thì bỏ qua. Trả về số khung thêm được.
    func addPlaybackBatch(_ id: String, day: String, kind: String, at: String, _ jobs: [Row]) throws -> Int {
        var added = 0
        try transaction {
            for job in jobs {
                added += try exec("INSERT OR IGNORE INTO playback_job (date, camera, window_start, window_end, batch_id) VALUES (?, ?, ?, ?, ?)",
                                  [.string(day), job["camera"] ?? .null, job["window_start"] ?? .null, job["window_end"] ?? .null, .string(id)])
            }
            if added > 0 {
                try exec("INSERT OR IGNORE INTO playback_batch (id, date, kind, created_at) VALUES (?, ?, ?, ?)",
                         [.string(id), .string(day), .string(kind), .string(at)])
            }
        }
        return added
    }

    func playbackJobs(day: String? = nil, camera: String? = nil, start: String? = nil, status: String? = nil, batch: String? = nil) throws -> [Row] {
        let filters = [("date", day), ("camera", camera), ("window_start", start), ("status", status), ("batch_id", batch)]
            .compactMap { column, value in value.map { (column, $0) } }
        let condition = filters.isEmpty ? "" : " WHERE " + filters.map { "\($0.0) = ?" }.joined(separator: " AND ")
        return try rows("SELECT * FROM playback_job\(condition) ORDER BY date, window_start, camera", filters.map { .string($0.1) })
    }

    func updatePlaybackJob(_ day: String, camera: String, start: String, _ fields: Row) throws {
        try update("playback_job", fields, where: "date = ? AND camera = ? AND window_start = ?", [.string(day), .string(camera), .string(start)])
    }

    func playbackResetRunning() throws -> Int { try exec("UPDATE playback_job SET status = 'pending', next_attempt_at = NULL WHERE status = 'running'") }
    /// Xoá hẳn để mở cửa lại thì khung được xếp hàng lại từ đầu.
    func playbackDropPending(_ day: String) throws { try exec("DELETE FROM playback_job WHERE date = ? AND status = 'pending'", [.string(day)]) }
    func playbackPurge(before day: String) throws {
        try exec("DELETE FROM playback_job WHERE date < ?", [.string(day)])
        try exec("DELETE FROM playback_batch WHERE date < ? AND status != 'open'", [.string(day)])
    }

    func openPlaybackBatches() throws -> [Row] { try rows("SELECT * FROM playback_batch WHERE status = 'open' ORDER BY created_at", []) }
    /// Đóng lượt đúng một lần; false nếu đã đóng, để không gửi tin trùng.
    func closePlaybackBatch(_ id: String, status: String, at: String) throws -> Bool {
        try exec("UPDATE playback_batch SET status = ?, closed_at = ? WHERE id = ? AND status = 'open'", [.string(status), .string(at), .string(id)]) == 1
    }

    // MARK: việc theo ngày

    func dayJob(_ day: String, camera: String) throws -> Row? {
        try rows("SELECT * FROM day_job WHERE date = ? AND camera = ?", [.string(day), .string(camera)]).first
    }
    func dayJobs() throws -> [Row] { try rows("SELECT * FROM day_job ORDER BY date", []) }
    func updateDayJob(_ day: String, camera: String, _ fields: Row) throws {
        try exec("INSERT OR IGNORE INTO day_job (date, camera) VALUES (?, ?)", [.string(day), .string(camera)])
        try update("day_job", fields, where: "date = ? AND camera = ?", [.string(day), .string(camera)])
    }
}

extension StateStore: TokenStore {
    func loadToken() throws -> EzvizToken? {
        guard let row = try rows("SELECT access_token, area_domain, expire_at_ms FROM token WHERE id = 1", []).first else { return nil }
        return EzvizToken(access: row["access_token"]?.string ?? "", area: row["area_domain"]?.string ?? "", expireMS: row["expire_at_ms"]?.looseInt ?? 0)
    }

    func saveToken(_ token: EzvizToken) throws {
        try exec("INSERT INTO token (id, access_token, area_domain, expire_at_ms) VALUES (1, ?, ?, ?) "
                 + "ON CONFLICT(id) DO UPDATE SET access_token = excluded.access_token, "
                 + "area_domain = excluded.area_domain, expire_at_ms = excluded.expire_at_ms",
                 [.string(token.access), .string(token.area), .int(token.expireMS)])
    }
}
