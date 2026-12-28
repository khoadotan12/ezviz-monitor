import Foundation

public struct SettingsError: Error, CustomStringConvertible {
    public let field: String
    public let message: String
    public var description: String { "\(field): \(message)" }
    public init(field: String, message: String) { self.field = field; self.message = message }
}

/// Sửa `config.toml` theo từng dòng để giữ chú thích; kiểm tra bằng `Config.parse` trước khi ghi (002 FR-114).
enum TomlEdit {
    // Mẫu kết thúc bằng `\s*$`: `.*$` của ICU không khớp dòng còn ký tự xuống dòng ở cuối.

    /// Tách dòng, giữ ký tự xuống dòng ở cuối mỗi dòng.
    static func lines(_ text: String) -> [String] {
        var out: [String] = [], line: [UInt8] = []
        for byte in text.utf8 {
            line.append(byte)
            if byte == 10 { out.append(String(decoding: line, as: UTF8.self)); line = [] }
        }
        if !line.isEmpty { out.append(String(decoding: line, as: UTF8.self)) }
        return out
    }

    private static func ended(_ line: String) -> String { line.utf8.last == 10 ? line : line + "\n" }
    private static func blank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func isHeader(_ line: String) -> Bool { line.first { !$0.isWhitespace } == "[" }
    private static func matches(_ line: String, _ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }
    private static func quoted(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }

    /// Tên kiểu như bản Python in ra.
    private static func unsupported(_ type: String) -> SettingsError { SettingsError(field: "value", message: "kiểu không hỗ trợ: \(type)") }

    static func value(_ value: JSONValue) throws -> String {
        switch value {
        case let .bool(b): return b ? "true" : "false"
        case let .int(i): return String(i)
        case let .string(s): return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        case .double: throw unsupported("float")
        case .null: throw unsupported("NoneType")
        case .array: throw unsupported("list")
        case .object: throw unsupported("dict")
        }
    }

    /// Đặt `key = value` trong bảng `table` (nil = phần đầu file), giữ chú thích cuối dòng và mọi dòng khác.
    static func set(_ text: String, table: String?, key: String, to value: JSONValue) throws -> String {
        var lines = lines(text)
        let rendered = try self.value(value)
        var start = 0
        if let table {
            guard let header = lines.firstIndex(where: { matches($0, #"^\s*\[\#(quoted(table))\]\s*(#.*)?\s*$"#) }) else {
                if let last = lines.popLast() { lines.append(ended(last)) }
                return lines.joined() + "\n[\(table)]\n\(key) = \(rendered)\n"
            }
            start = header + 1
        }
        let end = lines[start...].firstIndex(where: isHeader) ?? lines.count
        let pattern = try! NSRegularExpression(pattern: #"^(\s*\#(quoted(key))\s*=\s*)("(?:[^"\\]|\\.)*"|'[^']*'|[^\s#]+)(.*)$"#,
                                               options: .dotMatchesLineSeparators)
        for i in start..<end {
            let line = lines[i]
            guard let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            lines[i] = ended(String(line[Range(m.range(at: 1), in: line)!]) + rendered + String(line[Range(m.range(at: 3), in: line)!]))
            return lines.joined()
        }
        var insert = end
        while insert > start, blank(lines[insert - 1]) { insert -= 1 }
        if insert > 0 { lines[insert - 1] = ended(lines[insert - 1]) }
        lines.insert("\(key) = \(rendered)\n", at: insert)
        return lines.joined()
    }

    /// Thay các khối `[[cameras]]`; mọi dòng khác, kể cả chú thích, giữ nguyên.
    static func replaceCameras(_ text: String, _ cameras: [Record]) throws -> String {
        var out: [String] = [], position: Int?, inside = false
        for line in lines(text) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[[cameras]]") {
                inside = true
                position = position ?? out.count
                continue
            }
            if trimmed.hasPrefix("[") { inside = false }
            if !inside { out.append(line) }
        }
        var block = try cameras.map(cameraBlock).joined(separator: "\n")
        if let position {
            if position < out.count { block += "\n" }
            out.insert(block, at: position)
        } else {
            if let last = out.popLast() { out.append(ended(last)) }
            if let last = out.last, !blank(last) { out.append("\n") }
            out.append(block)
        }
        return out.joined()
    }

    private static func cameraBlock(_ camera: Record) throws -> String {
        var text = "[[cameras]]\n"
        for key in ["name", "serial", "channel", "door", "door_description", "enabled", "snapshot_seconds", "auto_playback"] {
            guard let v = camera[key], v != .null, v != .string("") else { continue }
            if ["enabled", "auto_playback"].contains(key), v == .bool(true) { continue }  // mặc định là true
            text += "\(key) = \(try value(v))\n"
        }
        return text
    }

    /// Thêm khoá vào cuối khối của camera có tên này (khối đó chưa có khoá).
    static func addToCamera(_ text: String, name: String, key: String, value rendered: String) -> String {
        var lines = lines(text)
        let named = #"^\s*name\s*=\s*["']\#(quoted(name))["']\s*(#.*)?\s*$"#
        for start in lines.indices where matches(lines[start], #"^\s*\[\[\s*cameras\s*\]\]\s*(#.*)?\s*$"#) {
            let end = lines[(start + 1)...].firstIndex(where: isHeader) ?? lines.count
            guard lines[(start + 1)..<end].contains(where: { matches($0, named) }) else { continue }
            var insert = end
            while insert > start + 1, blank(lines[insert - 1]) { insert -= 1 }
            lines[insert - 1] = ended(lines[insert - 1])
            lines.insert("\(key) = \(rendered)\n", at: insert)
            break
        }
        return lines.joined()
    }
}

public enum SettingsWriter {
    private static let simple: [(field: String, table: String?, key: String)] = [
        ("data_dir", nil, "data_dir"), ("retention_days", nil, "retention_days"), ("media_retention_days", nil, "media_retention_days"),
        ("playback_auto", "playback", "auto"), ("open_start", "schedule", "open_start"), ("open_end", "schedule", "open_end"),
        ("macos_notifications", "notify", "macos"), ("telegram_enabled", "notify", "telegram"),
    ]

    private static func validate(_ text: String, project: String) throws {
        do { _ = try Config.parse(toml: text, project: project) } catch let error as ConfigError {
            throw SettingsError(field: error.field, message: error.message)
        }
    }

    private static func save(_ path: String, _ text: String, mode: mode_t? = nil) throws {
        var info = stat()
        let keep = stat(path, &info) == 0 ? info.st_mode & 0o777 : 0o600
        try Files.writeAtomic(path, Data(text.utf8), mode: mode ?? keep)
    }

    /// `settings set`: sai thì không ghi gì. Trả về các file đã đổi.
    public static func apply(_ changes: JSONValue, project: String) throws -> [String] {
        guard let changes = changes.object else { throw SettingsError(field: "settings", message: "phải là một object JSON") }
        let known = Set(simple.map(\.field)).union(["cameras", "telegram_bot_token"])
        if let unknown = changes.keys.filter({ !known.contains($0) }).min() { throw SettingsError(field: unknown, message: "không hỗ trợ") }
        let path = project + "/config.toml"
        guard let data = FileManager.default.contents(atPath: path) else {
            throw SettingsError(field: "config.toml", message: "không tìm thấy file. Chạy lệnh setup trước")
        }
        let before = String(decoding: data, as: UTF8.self)
        var after = before
        for item in simple { if let v = changes[item.field] { after = try TomlEdit.set(after, table: item.table, key: item.key, to: v) } }
        if let cameras = changes["cameras"] {
            let blocks = cameras.array?.compactMap(\.object)
            guard let blocks, blocks.count == cameras.array?.count else {
                throw SettingsError(field: "cameras", message: "phải là danh sách camera")
            }
            after = try TomlEdit.replaceCameras(after, blocks)
        }
        try validate(after, project: project)
        // Kiểm tra token trước khi ghi file nào.
        var token: String?
        if let value = changes["telegram_bot_token"], value != .null {
            guard let text = value.string, text.isEmpty || matchesToken(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw SettingsError(field: "telegram_bot_token", message: "không đúng dạng token của @BotFather (số:chuỗi)")
            }
            guard FileManager.default.fileExists(atPath: project + "/.env") else {
                throw SettingsError(field: ".env", message: "không tìm thấy file .env")
            }
            token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var changed: [String] = []
        if after != before {
            try save(path, after)
            changed.append("config.toml")
        }
        if let token {
            try setEnv(["TELEGRAM_BOT_TOKEN": token].merging(token.isEmpty ? ["TELEGRAM_CHAT_ID": ""] : [:]) { $1 }, project: project)
            changed.append(".env")
        }
        return changed
    }

    private static func matchesToken(_ text: String) -> Bool { text.range(of: #"^\d+:[A-Za-z0-9_-]{20,}$"#, options: .regularExpression) != nil }

    /// Đặt giá trị trong `.env`, giữ nguyên các dòng khác; file luôn có quyền 0600.
    static func setEnv(_ values: [String: String], project: String) throws {
        let path = project + "/.env"
        var lines = TomlEdit.lines(String(decoding: FileManager.default.contents(atPath: path) ?? Data(), as: UTF8.self))
        for (key, value) in values.sorted(by: { $0.key < $1.key }) {
            let pattern = #"^\s*(export\s+)?'?\#(key)'?\s*(=|$)"#
            let entry = "\(key)=\(value)\n"
            if lines.contains(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
                lines = lines.map { $0.range(of: pattern, options: .regularExpression) != nil ? entry : $0 }
            } else {
                if let last = lines.popLast() { lines.append(last.utf8.last == 10 ? last : last + "\n") }
                lines.append(entry)
            }
        }
        try save(path, lines.joined(), mode: 0o600)
    }

    /// `telegram-link`: lấy chat ID từ tin /start mới nhất rồi gửi một tin thử.
    public static func linkTelegram(project: String, http: HTTPTransport = SystemHTTP()) async -> [String: JSONValue] {
        func failed(_ text: String) -> [String: JSONValue] { ["ok": .bool(false), "error": .string(Redactor.redact(text))] }
        let env = DotEnv.load(project: project)
        env.values.forEach(Redactor.register)
        guard let token = env["TELEGRAM_BOT_TOKEN"], !token.isEmpty else {
            return failed("Chưa có token bot. Tạo bot với @BotFather rồi dán token vào Settings.")
        }
        do {
            var chat = env["TELEGRAM_CHAT_ID"] ?? ""
            if chat.isEmpty {
                guard let found = try await Telegram(token: token, chat: "", http: http).latestChat() else {
                    return failed("Chưa thấy tin nhắn nào. Mở bot trong Telegram, gửi /start rồi bấm lại.")
                }
                chat = found
                try setEnv(["TELEGRAM_CHAT_ID": chat], project: project)
            }
            try await Telegram(token: token, chat: chat, http: http).send("✅ EZVIZ Monitor đã kết nối Telegram. Thông báo camera sẽ gửi về đây.")
            return ["ok": .bool(true)]
        } catch { return failed("\(error)") }
    }

    // MARK: cập nhật một lần của 005

    static let migration005 = "005-open-end-1330-h3c-300"

    /// Giờ đóng cửa mặc định cũ 12:00 thành 13:30; H3C chưa có chu kỳ riêng thì đặt 300 giây.
    /// Chạy đúng một lần cho mỗi state DB: người dùng sửa lại sau đó thì không bị ghi đè.
    static func migrate(project: String, state: StateStore, now: Date) throws -> [String] {
        let path = project + "/config.toml"
        guard try !state.migrationApplied(migration005), let data = FileManager.default.contents(atPath: path) else { return [] }
        let before = String(decoding: data, as: UTF8.self)
        var after = before, changes: [String] = []
        let raw: [String: JSONValue]
        do { raw = try Toml.parse(before) } catch { throw SettingsError(field: "config.toml", message: "sai cú pháp TOML: \(error)") }
        if raw["schedule"]?["open_end"] == .string("12:00") {
            after = try TomlEdit.set(after, table: "schedule", key: "open_end", to: .string("13:30"))
            changes.append("schedule.open_end 12:00 → 13:30")
        }
        if raw["cameras"]?.array?.contains(where: { $0["name"] == .string("H3C") && $0["snapshot_seconds"] == nil }) ?? false {
            let updated = TomlEdit.addToCamera(after, name: "H3C", key: "snapshot_seconds", value: "300")
            if updated != after { changes.append("H3C.snapshot_seconds = 300") }
            after = updated
        }
        if after != before {
            try validate(after, project: project)
            try save(path, after)
        }
        try state.markMigration(migration005, at: ShopTime.iso(now))
        return changes
    }
}
