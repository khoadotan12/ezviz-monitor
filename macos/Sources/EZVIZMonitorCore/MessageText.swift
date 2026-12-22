import Foundation
import os

/// Dịch các câu tiếng Việt do backend gửi lên (nhật ký, lỗi, tiến độ tải) và các câu app lưu lại để hiện sau.
/// Câu gốc luôn được giữ bằng tiếng Việt và dịch lúc hiển thị, nên đổi ngôn ngữ thì nhật ký cũ cũng đổi theo.
/// Không có trong bảng thì hiện nguyên câu gốc. `tests/unit/test_ui_messages.py` kiểm tra bảng có đủ câu của backend.
public enum MessageText {
    /// Dùng trong view: tiếng Việt thì trả nguyên câu.
    public static func show(_ text: String) -> String {
        LanguageStore.shared.current == .vi ? text : english(text)
    }

    public static func english(_ text: String) -> String {
        if let hit = cache.withLock({ $0[text] }) { return hit }
        let out = translate(text, depth: 0) ?? text
        cache.withLock { c in
            if c.count > 3000 { c.removeAll() }
            c[text] = out
        }
        return out
    }

    private struct Rule {
        let regex: NSRegularExpression
        let english: [String]  // các đoạn chữ xen giữa chỗ trống
        let order: [Int]       // chỗ trống thứ i lấy nhóm nào
        let weight: Int
    }

    private static let cache = OSAllocatedUnfairLock(initialState: [String: String]())

    private static let table: (exact: [String: String], rules: [Rule]) = {
        var exact: [String: String] = [:]
        var rules: [Rule] = []
        for line in MessageCatalog.text.split(separator: "\n") {
            guard let sep = line.range(of: " => ") else { continue }
            let vi = String(line[..<sep.lowerBound]), en = String(line[sep.upperBound...])
            if vi.contains("{}") { rules.append(rule(vi, en)) } else { exact[vi] = en }
        }
        // Câu có nhiều chữ cố định hơn thì khớp trước.
        return (exact, rules.sorted { $0.weight > $1.weight })
    }()

    private static func rule(_ vi: String, _ en: String) -> Rule {
        let parts = vi.components(separatedBy: "{}")
        // Câu không có " · " thì chỗ trống không được nuốt qua " · " (dấu ngăn các phần của câu ghép).
        let hole = vi.contains(" · ") ? "(.+?)" : "((?:(?! · ).)+?)"
        let pattern = "^" + parts.map(NSRegularExpression.escapedPattern(for:)).joined(separator: hole) + "$"
        // Tiếng Anh: {} lấy lần lượt, {2} lấy chỗ trống thứ 2.
        var pieces: [String] = [""], order: [Int] = [], next = 1
        var rest = Substring(en)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            pieces[pieces.count - 1] += rest[..<open]
            let n = Int(rest[rest.index(after: open)..<close]) ?? next
            order.append(n)
            next = n + 1
            pieces.append("")
            rest = rest[rest.index(after: close)...]
        }
        pieces[pieces.count - 1] += rest
        // swiftlint:disable:next force_try
        return Rule(regex: try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                    english: pieces, order: order, weight: parts.reduce(0) { $0 + $1.count })
    }

    /// nil khi không dịch được phần nào.
    private static func translate(_ text: String, depth: Int) -> String? {
        guard depth < 8, text.contains(where: { !$0.isASCII }) else { return nil }
        if text.hasSuffix("."), !text.hasSuffix(".."), text.count > 1 {
            return translate(String(text.dropLast()), depth: depth + 1).map { $0 + "." }
        }
        if let e = table.exact[text] { return e }
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        for r in table.rules {
            guard let m = r.regex.firstMatch(in: text, range: all) else { continue }
            var out = r.english[0]
            for (i, group) in r.order.enumerated() {
                let value = ns.substring(with: m.range(at: group))
                out += (translate(value, depth: depth + 1) ?? value) + r.english[i + 1]
            }
            return out
        }
        // Câu ghép ("Đang tải · C6N · 3/6 đoạn", "trường: lỗi. Gợi ý"): dịch từng phần.
        for sep in [" · ", ". ", " — ", ": "] where text.contains(sep) {
            let parts = sep == ": " ? splitFirst(text, sep) : text.components(separatedBy: sep)
            let done = parts.map { translate($0, depth: depth + 1) }
            if done.contains(where: { $0 != nil }) {
                return zip(parts, done).map { $1 ?? $0 }.joined(separator: sep)
            }
        }
        return nil
    }

    private static func splitFirst(_ text: String, _ sep: String) -> [String] {
        guard let r = text.range(of: sep) else { return [text] }
        return [String(text[..<r.lowerBound]), String(text[r.upperBound...])]
    }
}
