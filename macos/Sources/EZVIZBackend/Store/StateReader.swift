import Foundation
import SQLite3

public struct StateError: Error, CustomStringConvertible {
    public let description: String
}

/// Đọc state DB mà không ghi gì (100 R3, FR-S08): chạy được cùng lúc với backend đang giám sát.
/// DB chưa có, hoặc thiếu bảng/cột vì từ version cũ, thì coi như chưa có dữ liệu.
public final class StateReader {
    public typealias Row = [String: JSONValue]
    private var db: OpaquePointer?

    public init(path: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return }
        // SQLite của macOS để lại -wal rỗng sau khi đóng. Không có gì chờ trong đó thì đọc thẳng file DB (immutable),
        // SQLite sẽ không đụng tới -wal và -shm.
        let size = (try? fm.attributesOfItem(atPath: path + "-wal")[.size] as? Int) ?? 0
        let wal = size > 0
        if wal, !fm.fileExists(atPath: path + "-shm") {
            // Mở lúc này SQLite sẽ tự tạo file -shm; để cho backend chính làm.
            throw StateError(description: "Cơ sở dữ liệu trạng thái chưa được đóng đúng cách. Mở app EZVIZ Monitor một lần rồi thử lại.")
        }
        var url = URLComponents()
        url.scheme = "file"
        url.path = path
        if !wal { url.queryItems = [URLQueryItem(name: "immutable", value: "1")] }
        let code = sqlite3_open_v2(url.string ?? path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard code == SQLITE_OK else {
            let reason = db.map { String(cString: sqlite3_errmsg($0)) } ?? "mã \(code)"
            sqlite3_close_v2(db)
            db = nil
            throw StateError(description: "Không đọc được cơ sở dữ liệu trạng thái: \(reason)")
        }
        sqlite3_busy_timeout(db, 5000)
    }

    deinit { sqlite3_close_v2(db) }

    public func rows(_ sql: String, _ params: [String] = []) throws -> [Row] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let reason = String(cString: sqlite3_errmsg(db))
            if reason.hasPrefix("no such table") || reason.hasPrefix("no such column") { return [] }
            throw StateError(description: "Không đọc được cơ sở dữ liệu trạng thái: \(reason)")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, p) in params.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), p, -1, transient) }
        var out: [Row] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                var row: Row = [:]
                for i in 0..<sqlite3_column_count(stmt) { row[String(cString: sqlite3_column_name(stmt, i))] = value(stmt, i) }
                out.append(row)
            case SQLITE_DONE: return out
            default: throw StateError(description: "Không đọc được cơ sở dữ liệu trạng thái: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    private func value(_ stmt: OpaquePointer?, _ i: Int32) -> JSONValue {
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER: return .int(Int(sqlite3_column_int64(stmt, i)))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(stmt, i))
        case SQLITE_NULL: return .null
        default: return sqlite3_column_text(stmt, i).map { .string(String(cString: $0)) } ?? .null
        }
    }

    // MARK: truy vấn

    public func camera(serial: String) throws -> Row { try rows("SELECT * FROM camera_state WHERE serial = ?", [serial]).first ?? [:] }

    public func closedDays(since day: String) throws -> [String] {
        try rows("SELECT date FROM closed_day WHERE date >= ? ORDER BY date", [day]).compactMap { $0["date"]?.string }
    }

    public func latestPollAt() throws -> String? { try rows("SELECT MAX(last_poll_at) AS v FROM checkpoint").first?["v"]?.string }

    public func pendingTelegram() throws -> Int {
        try rows("SELECT COUNT(*) AS n FROM outbox WHERE status = 'pending'").first?["n"]?.looseInt ?? 0
    }

    public func playbackJobs(camera: String, since day: String) throws -> [Row] {
        try rows("SELECT * FROM playback_job WHERE camera = ? AND date >= ? ORDER BY date, window_start, camera", [camera, day])
    }

    public func lastDayJob(camera: String) throws -> Row? {
        try rows("SELECT * FROM day_job WHERE camera = ? ORDER BY date", [camera]).last
    }
}
