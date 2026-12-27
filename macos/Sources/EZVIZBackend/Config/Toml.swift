import Foundation

public struct TomlError: Error, CustomStringConvertible {
    public let line: Int
    public let message: String
    public var description: String { "\(message) (dòng \(line))" }
}

/// Bộ đọc phần TOML mà config.toml dùng (100 R2). Không hỗ trợ ngày giờ: gặp thì báo lỗi.
public struct Toml {
    private final class Table {
        var items: [String: Item] = [:]
        var defined = false   // đã có dòng [tên] hoặc được tạo bằng khoá có dấu chấm
    }
    private enum Item {
        case value(JSONValue)
        case table(Table)
        case tables([Table])
    }

    private let chars: [Character]
    private var i = 0
    private var line = 1

    private init(_ text: String) { chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n")) }

    public static func parse(_ text: String) throws -> [String: JSONValue] {
        var p = Toml(text)
        return try p.document()
    }

    private func fail(_ message: String) -> TomlError { TomlError(line: line, message: message) }
    private var c: Character? { i < chars.count ? chars[i] : nil }
    private func at(_ offset: Int) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }

    private mutating func next() {
        if chars[i] == "\n" { line += 1 }
        i += 1
    }
    private mutating func blanks() { while c == " " || c == "\t" { next() } }
    private mutating func comment() { if c == "#" { while let ch = c, ch != "\n" { _ = ch; next() } } }
    private mutating func gaps() {
        while let ch = c, ch == " " || ch == "\t" || ch == "\n" || ch == "#" { if ch == "#" { comment() } else { next() } }
    }
    private mutating func expect(_ ch: Character) throws {
        guard c == ch else { throw fail("thiếu '\(ch)'") }
        next()
    }
    private mutating func endOfLine() throws {
        blanks()
        comment()
        guard c == nil || c == "\n" else { throw fail("thừa ký tự sau giá trị") }
    }

    private mutating func document() throws -> [String: JSONValue] {
        let root = Table()
        var current = root
        while true {
            gaps()
            guard c != nil else { break }
            if c == "[" {
                next()
                let many = c == "["
                if many { next() }
                blanks()
                let path = try keyPath()
                try expect("]")
                if many { try expect("]") }
                try endOfLine()
                current = try open(path, in: root, many: many)
            } else {
                let path = try keyPath()
                try expect("=")
                blanks()
                let value = try self.value()
                try endOfLine()
                try assign(path, value, in: current)
            }
        }
        return Self.plain(root)
    }

    private func open(_ path: [String], in root: Table, many: Bool) throws -> Table {
        var table = root
        for key in path.dropLast() {
            switch table.items[key] {
            case nil:
                let t = Table()
                table.items[key] = .table(t)
                table = t
            case let .table(t): table = t
            case let .tables(list): table = list[list.count - 1]
            case .value: throw fail("'\(key)' đã là một giá trị")
            }
        }
        let key = path[path.count - 1]
        let t = Table()
        t.defined = true
        switch (table.items[key], many) {
        case (nil, true): table.items[key] = .tables([t])
        case let (.tables(list), true): table.items[key] = .tables(list + [t])
        case (nil, false): table.items[key] = .table(t)
        case let (.table(old), false) where !old.defined:
            old.defined = true
            return old
        default: throw fail("bảng '\(path.joined(separator: "."))' bị khai báo hai lần")
        }
        return t
    }

    private func assign(_ path: [String], _ value: JSONValue, in start: Table) throws {
        var table = start
        for key in path.dropLast() {
            switch table.items[key] {
            case nil:
                let t = Table()
                t.defined = true
                table.items[key] = .table(t)
                table = t
            case let .table(t): table = t
            default: throw fail("'\(key)' không phải là bảng")
            }
        }
        let key = path[path.count - 1]
        guard table.items[key] == nil else { throw fail("khoá '\(key)' bị lặp") }
        table.items[key] = .value(value)
    }

    private static func plain(_ table: Table) -> [String: JSONValue] {
        table.items.mapValues {
            switch $0 {
            case let .value(v): return v
            case let .table(t): return .object(plain(t))
            case let .tables(list): return .array(list.map { .object(plain($0)) })
            }
        }
    }

    // MARK: khoá và giá trị

    private mutating func keyPath() throws -> [String] {
        var path: [String] = []
        while true {
            blanks()
            if c == "\"" || c == "'" {
                path.append(try string(allowMultiline: false))
            } else {
                var key = ""
                while let ch = c, ch.isASCII, ch.isLetter || ch.isNumber || ch == "_" || ch == "-" { key.append(ch); next() }
                guard !key.isEmpty else { throw fail("khoá không hợp lệ") }
                path.append(key)
            }
            blanks()
            guard c == "." else { return path }
            next()
        }
    }

    private mutating func value() throws -> JSONValue {
        switch c {
        case "\"", "'": return .string(try string(allowMultiline: true))
        case "[":
            next()
            var list: [JSONValue] = []
            while true {
                gaps()
                if c == "]" { next(); return .array(list) }
                list.append(try value())
                gaps()
                if c == "," { next() } else if c != "]" { throw fail("mảng thiếu dấu phẩy hoặc ']'") }
            }
        case "{":
            next()
            let table = Table()
            blanks()
            if c == "}" { next(); return .object([:]) }
            while true {
                let path = try keyPath()
                try expect("=")
                blanks()
                try assign(path, try value(), in: table)
                blanks()
                if c == "}" { next(); return .object(Self.plain(table)) }
                try expect(",")
            }
        default:
            var word = ""
            while let ch = c, ch.isASCII, ch.isLetter || ch.isNumber || "+-._:".contains(ch) { word.append(ch); next() }
            return try scalar(word)
        }
    }

    private func scalar(_ word: String) throws -> JSONValue {
        switch word {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "inf", "+inf": return .double(.infinity)
        case "-inf": return .double(-.infinity)
        case "nan", "+nan", "-nan": return .double(.nan)
        default: break
        }
        func matches(_ pattern: String) -> Bool { word.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        let digits = word.replacingOccurrences(of: "_", with: "")
        if matches("[+-]?(0|[1-9](_?[0-9])*)"), let n = Int(digits) { return .int(n) }
        for (prefix, radix, set) in [("0x", 16, "[0-9A-Fa-f]"), ("0o", 8, "[0-7]"), ("0b", 2, "[01]")]
        where matches("\(prefix)\(set)(_?\(set))*") {
            if let n = Int(digits.dropFirst(2), radix: radix) { return .int(n) }
        }
        if matches(#"[+-]?(0|[1-9](_?[0-9])*)(\.[0-9](_?[0-9])*)?([eE][+-]?[0-9](_?[0-9])*)?"#), let d = Double(digits) {
            return .double(d)
        }
        throw fail(word.isEmpty ? "thiếu giá trị" : "giá trị không hợp lệ: \(word)")
    }

    private mutating func string(allowMultiline: Bool) throws -> String {
        let quote = c!
        if allowMultiline, at(1) == quote, at(2) == quote {
            next(); next(); next()
            if c == "\n" { next() }
            var out = ""
            while true {
                guard let ch = c else { throw fail("chuỗi chưa đóng") }
                if ch == quote, at(1) == quote, at(2) == quote {
                    next(); next(); next()
                    while c == quote { out.append(quote); next() }
                    return out
                }
                if ch == "\\", quote == "\"" {
                    var j = i + 1
                    while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
                    if j < chars.count, chars[j] == "\n" {
                        next()
                        while let w = c, w == " " || w == "\t" || w == "\n" { _ = w; next() }
                    } else {
                        out.append(try escape())
                    }
                } else {
                    out.append(ch)
                    next()
                }
            }
        }
        next()
        var out = ""
        while true {
            guard let ch = c, ch != "\n" else { throw fail("chuỗi chưa đóng") }
            if ch == quote { next(); return out }
            if ch == "\\", quote == "\"" { out.append(try escape()) } else { out.append(ch); next() }
        }
    }

    private mutating func escape() throws -> Character {
        next()
        guard let ch = c else { throw fail("chuỗi chưa đóng") }
        next()
        if let simple: Character = ["b": "\u{08}", "t": "\t", "n": "\n", "f": "\u{0C}", "r": "\r", "\"": "\"", "\\": "\\"][ch] {
            return simple
        }
        guard ch == "u" || ch == "U" else { throw fail("ký tự thoát không hợp lệ: \\\(ch)") }
        var hex = ""
        for _ in 0..<(ch == "u" ? 4 : 8) { if let h = c { hex.append(h); next() } }
        guard let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) else { throw fail("mã Unicode không hợp lệ") }
        return Character(scalar)
    }
}
