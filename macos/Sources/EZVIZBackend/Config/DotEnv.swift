import Foundation

/// Đọc `.env` theo cách của python-dotenv: `export`, dấu nháy, chú thích cuối dòng, `${TÊN}`.
public enum DotEnv {
    public static func load(project: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        guard let data = FileManager.default.contents(atPath: project + "/.env") else { return [:] }
        return parse(String(decoding: data, as: UTF8.self), environment: environment)
    }

    public static func parse(_ text: String, environment: [String: String] = [:]) -> [String: String] {
        var out: [String: String] = [:]
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var i = 0
        func skipBlank() { while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 } }
        func skipLine() { while i < chars.count, chars[i] != "\n" { i += 1 } }
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            guard i < chars.count else { break }
            if chars[i] == "#" { skipLine(); continue }
            if String(chars[i..<min(i + 6, chars.count)]) == "export", i + 6 < chars.count, chars[i + 6] == " " || chars[i + 6] == "\t" {
                i += 6
                skipBlank()
            }
            var key = ""
            if i < chars.count, chars[i] == "'" {
                i += 1
                while i < chars.count, chars[i] != "'" { key.append(chars[i]); i += 1 }
                i += 1
            } else {
                while i < chars.count, chars[i] != "=", chars[i] != "#", !chars[i].isWhitespace { key.append(chars[i]); i += 1 }
            }
            skipBlank()
            guard i < chars.count, chars[i] == "=" else {
                if !key.isEmpty, i >= chars.count || chars[i] == "\n" || chars[i] == "#" { out[key] = "" }
                skipLine()
                continue
            }
            i += 1
            skipBlank()
            var value = ""
            if i < chars.count, chars[i] == "'" || chars[i] == "\"" {
                let quote = chars[i]
                var closed = false
                i += 1
                while i < chars.count {
                    let c = chars[i]
                    i += 1
                    if c == quote { closed = true; break }
                    if c == "\\", i < chars.count {
                        value += unescape(chars[i], quote: quote)
                        i += 1
                    } else {
                        value.append(c)
                    }
                }
                skipBlank()
                // Còn chữ sau dấu nháy đóng: dòng sai, bỏ qua như python-dotenv.
                guard closed, i >= chars.count || chars[i] == "\n" || chars[i] == "#" else { skipLine(); continue }
                skipLine()
            } else {
                let start = i
                skipLine()
                let raw = String(chars[start..<i])
                let cut = raw.range(of: #"\s+#.*"#, options: .regularExpression).map { String(raw[..<$0.lowerBound]) } ?? raw
                value = cut.trimmingCharacters(in: .whitespaces)
            }
            guard !key.isEmpty else { continue }
            out[key] = expand(value, known: out, environment: environment)
        }
        return out.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func unescape(_ c: Character, quote: Character) -> String {
        if c == "\\" || c == quote { return String(c) }
        if quote == "\"", let mapped: String = ["n": "\n", "r": "\r", "t": "\t", "'": "'", "a": "\u{07}", "b": "\u{08}",
                                                "f": "\u{0C}", "v": "\u{0B}"][c] { return mapped }
        return "\\" + String(c)
    }

    private static func expand(_ value: String, known: [String: String], environment: [String: String]) -> String {
        guard value.contains("${") else { return value }
        let re = try! NSRegularExpression(pattern: #"\$\{([^\}:]*)(?::-([^\}]*))?\}"#)
        var out = value
        for m in re.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            let name = String(value[Range(m.range(at: 1), in: value)!])
            let fallback = Range(m.range(at: 2), in: value).map { String(value[$0]) } ?? ""
            out.replaceSubrange(Range(m.range, in: value)!, with: known[name] ?? environment[name] ?? fallback)
        }
        return out
    }
}
