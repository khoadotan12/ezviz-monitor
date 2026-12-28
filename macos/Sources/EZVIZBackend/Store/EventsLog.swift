import Foundation

typealias Record = [String: JSONValue]

/// Một dòng JSON theo thứ tự khoá cố định, dễ đọc như bản Python.
enum JSONLine {
    private static let order: [String: Int] = {
        let keys = ["id", "type", "camera", "device_serial", "timestamp", "date", "window", "abnormal", "source", "camera_online",
                    "event_type", "event_name", "image", "image_status", "status_kind", "detail",
                    "clip", "clip_start", "clip_end", "duration_s", "alarm_ids", "clip_status",
                    "open_start", "open_end", "events_count", "person_events_count", "clips_count", "clips_total_s",
                    "scheduled_count", "gaps", "clip_fallback_reason", "store_closed", "note", "from", "to", "reason",
                    "title", "body", "photos", "created_at"]
        return Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
    }()

    static func encode(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case let .bool(b): return b ? "true" : "false"
        case let .int(i): return String(i)
        case let .double(d): return d.isFinite ? "\(d)" : "null"
        case let .string(s): return quote(s)
        case let .array(a): return "[" + a.map(encode).joined(separator: ",") + "]"
        case let .object(o):
            let keys = o.keys.sorted { (order[$0] ?? .max, $0) < (order[$1] ?? .max, $1) }
            return "{" + keys.map { quote($0) + ":" + encode(o[$0]!) }.joined(separator: ",") + "}"
        }
    }

    private static func quote(_ text: String) -> String {
        var out = "\""
        for c in text.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where c.value < 0x20: out += String(format: "\\u%04x", c.value)
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
}

extension Record {
    /// Các trường chung của mọi bản ghi (001 data-model.md §4).
    static func make(id: String = UUID().uuidString.lowercased(), type: String, camera: Camera, when: Date, window: String,
                     abnormal: Bool, source: String, online: Bool?, _ extra: Record) -> Record {
        let common: Record = [
            "id": .string(id), "type": .string(type), "camera": .string(camera.name), "device_serial": .string(camera.serial),
            "timestamp": .string(ShopTime.iso(when)), "date": .string(ShopTime.day(when)), "window": .string(window),
            "abnormal": .bool(abnormal), "source": .string(source), "camera_online": online.map(JSONValue.bool) ?? .null,
        ]
        return common.merging(extra) { $1 }
    }

    func text(_ key: String) -> String? { self[key]?.string }
    func time(_ key: String) -> Date? { self[key]?.string.flatMap(ShopTime.parse) }
}

/// Ghi `events.jsonl` (001 FR-018, FR-021). Với mỗi `id`, dòng cuối là trạng thái hiện tại.
final class EventsLog {
    private static let log = Log("store.events_log")
    let path: String
    private var latest: [String: Record] = [:]

    init(path: String) throws {
        self.path = path
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try repairTail()
        buildIndex()
    }

    /// Cắt dòng cuối ghi dở do tiến trình bị dừng giữa chừng.
    private func repairTail() throws {
        guard let data = FileManager.default.contents(atPath: path), let last = data.last, last != 10 else { return }
        let keep = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        Self.log.warning("events.jsonl: bỏ dòng cuối ghi dở (\(data.count - keep) byte)")
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(keep))
    }

    private func lines() -> [(raw: Data, record: Record)] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        var out: [(Data, Record)] = []
        for (i, line) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() where !line.isEmpty {
            if let r = (try? JSONValue.parse(Data(line)))?.object { out.append((Data(line), r)) } else {
                Self.log.warning("events.jsonl dòng \(i + 1) không phải JSON")
            }
        }
        return out
    }

    private func buildIndex() {
        latest = [:]
        for (_, r) in lines() { if let id = r.text("id") { latest[id] = r } }
    }

    func latest(_ id: String) -> Record? { latest[id] }
    func records() -> [Record] { Array(latest.values) }
    func countLines(where match: (Record) -> Bool) -> Int { lines().filter { match($0.record) }.count }

    func append(_ record: Record) throws {
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((JSONLine.encode(.object(record)) + "\n").utf8))
        try handle.synchronize()
        if let id = record.text("id") { latest[id] = record }
    }

    /// Bỏ các dòng không thoả `keep`; dòng còn lại giữ nguyên từng byte. Trả về số dòng bị bỏ.
    func rewrite(keep: (Record) -> Bool) throws -> Int {
        let all = lines()
        let kept = all.filter { keep($0.record) }
        guard kept.count < all.count else { return 0 }
        var data = Data()
        for line in kept { data.append(line.raw); data.append(10) }
        try Files.writeAtomic(path, data)
        buildIndex()
        return all.count - kept.count
    }
}

enum Files {
    /// Ghi file tạm cạnh đích rồi đổi tên, để không ai đọc phải file ghi dở.
    static func writeAtomic(_ path: String, _ data: Data, temporary: String? = nil, mode: mode_t = 0o644) throws {
        let tmp = temporary ?? path + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode)
        guard fd >= 0 else { throw posix() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(tmp, path) == 0 else { throw posix() }
        } catch {
            unlink(tmp)
            throw error
        }
    }

    static func posix() -> StateError { StateError(description: String(cString: strerror(errno))) }

    static func write(_ path: String, _ text: String) throws { try writeAtomic(path, Data(text.utf8)) }
}
