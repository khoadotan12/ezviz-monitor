import Foundation
import SQLite3

public struct StateError: Error, CustomStringConvertible {
    public let description: String
}

/// Câu truy vấn dùng chung cho bản chỉ đọc (`StateReader`) và bản đang giám sát (`StateStore`).
public protocol StateQuery: AnyObject {
    typealias Row = [String: JSONValue]
    func rows(_ sql: String, _ params: [JSONValue]) throws -> [Row]
}

/// Đọc state DB mà không ghi gì (100 R3, FR-S08): chạy được cùng lúc với backend đang giám sát.
/// DB chưa có, hoặc thiếu bảng/cột vì từ version cũ, thì coi như chưa có dữ liệu.
public final class StateReader: StateQuery {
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

    public func rows(_ sql: String, _ params: [JSONValue]) throws -> [Row] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let reason = String(cString: sqlite3_errmsg(db))
            if reason.hasPrefix("no such table") || reason.hasPrefix("no such column") { return [] }
            throw StateError(description: "Không đọc được cơ sở dữ liệu trạng thái: \(reason)")
        }
        SQLite.bind(stmt, params)
        guard let out = SQLite.fetch(stmt) else {
            throw StateError(description: "Không đọc được cơ sở dữ liệu trạng thái: \(String(cString: sqlite3_errmsg(db)))")
        }
        return out
    }
}

enum SQLite {
    static func bind(_ stmt: OpaquePointer?, _ params: [JSONValue]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, p) in params.enumerated() {
            let i = Int32(index + 1)
            switch p {
            case let .string(s): sqlite3_bind_text(stmt, i, s, -1, transient)
            case let .int(n): sqlite3_bind_int64(stmt, i, Int64(n))
            case let .bool(b): sqlite3_bind_int64(stmt, i, b ? 1 : 0)
            case let .double(d): sqlite3_bind_double(stmt, i, d)
            default: sqlite3_bind_null(stmt, i)
            }
        }
    }

    /// Chạy hết câu lệnh; nil nếu SQLite báo lỗi.
    static func fetch(_ stmt: OpaquePointer?) -> [StateQuery.Row]? {
        var out: [StateQuery.Row] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                var row: StateQuery.Row = [:]
                for i in 0..<sqlite3_column_count(stmt) { row[String(cString: sqlite3_column_name(stmt, i))] = value(stmt, i) }
                out.append(row)
            case SQLITE_DONE: return out
            default: return nil
            }
        }
    }

    private static func value(_ stmt: OpaquePointer?, _ i: Int32) -> JSONValue {
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER: return .int(Int(sqlite3_column_int64(stmt, i)))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(stmt, i))
        case SQLITE_NULL: return .null
        default: return sqlite3_column_text(stmt, i).map { .string(String(cString: $0)) } ?? .null
        }
    }
}

public extension StateQuery {
    func camera(serial: String) throws -> Row { try rows("SELECT * FROM camera_state WHERE serial = ?", [.string(serial)]).first ?? [:] }

    func closedDays(since day: String) throws -> [String] {
        try rows("SELECT date FROM closed_day WHERE date >= ? ORDER BY date", [.string(day)]).compactMap { $0["date"]?.string }
    }

    func latestPollAt() throws -> String? { try rows("SELECT MAX(last_poll_at) AS v FROM checkpoint", []).first?["v"]?.string }

    func pendingTelegram() throws -> Int {
        try rows("SELECT COUNT(*) AS n FROM outbox WHERE status = 'pending'", []).first?["n"]?.looseInt ?? 0
    }

    func playbackJobs(camera: String, since day: String) throws -> [Row] {
        try rows("SELECT * FROM playback_job WHERE camera = ? AND date >= ? ORDER BY date, window_start, camera", [.string(camera), .string(day)])
    }

    func lastDayJob(camera: String) throws -> Row? {
        try rows("SELECT * FROM day_job WHERE camera = ? ORDER BY date", [.string(camera)]).last
    }
}
