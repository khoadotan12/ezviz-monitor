import EZVIZMonitorCore
import XCTest

/// Mọi câu tiếng Việt backend gửi lên app phải có bản tiếng Anh trong MessageCatalog.swift
/// (006, 100 FR-S04; bản Python: tests/unit/test_ui_messages.py).
final class MessageCatalogTests: XCTestCase {
    /// Chữ không đi qua bảng dịch: tin gửi người dùng (luôn tiếng Việt), dữ liệu cho ChatGPT, kết quả app tự dịch.
    private static let skipFiles = ["ChatGPTReadme.swift"]
    private static let skipCalls = ["Notice(", "telegram?.send(", ".send(\"", "\"detail\"", "detail = ", "title = ", "title: ", "lines.append(", "extra[\"note\"]", "return Notice"]

    /// Tên sự kiện và từ khoá trong dữ liệu hoặc tin gửi; `Trạng thái ban đầu`… là trường `detail` của events.jsonl.
    private static let data: Set<String> = [
        "Phát hiện chuyển động", "Vượt đường kẻ", "Xâm nhập vùng", "phát hiện người", "Sự kiện 7", "người", "chuyển động", "di chuyển",
        "xâm nhập", "vượt đường", "☀️ Tổng kết", "📥 Trong lúc Mac tắt", "Trạng thái ban đầu", "Camera offline từ 7",
        "Camera không còn trong tài khoản EZVIZ", " · mất kết nối 7 phút", "từ 7 đến 7 (7) ", "7 ×7",
        "chưa kiểm tra", "không có thẻ", "bình thường",  // trường `sd`, app không hiện
    ]

    private func literals(_ source: String) -> [(line: Int, text: String)] {
        var out: [(Int, String)] = [], statement = "", skipping = false
        for (i, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") { continue }
            // Dòng nối tiếp ("+ …", "body: …") thuộc câu lệnh phía trên.
            let continues = ["+ ", "? ", ": ", "body: ", "title: "].contains { line.hasPrefix($0) }
            if !continues { skipping = false }
            if Self.skipCalls.contains(where: line.contains) { skipping = true }
            if skipping { statement = ""; continue }
            var parts: [String] = [], current: String?, depth = 0, chars = Array(line), j = 0
            chars.append("\n")
            while j < chars.count - 1 {
                let c = chars[j]
                if current == nil {
                    if c == "/" && chars[j + 1] == "/" { break }
                    if c == "\"" { current = "" }
                } else if c == "\\" {
                    if chars[j + 1] == "(" {
                        depth = 1
                        j += 2
                        while j < chars.count, depth > 0 { depth += chars[j] == "(" ? 1 : chars[j] == ")" ? -1 : 0; j += 1 }
                        current! += "7"
                        continue
                    }
                    current!.append(chars[j + 1])
                    j += 1
                } else if c == "\"" {
                    parts.append(current!)
                    current = nil
                } else { current!.append(c) }
                j += 1
            }
            if line.hasPrefix("+ "), let first = parts.first, !out.isEmpty, !statement.isEmpty {
                out[out.count - 1].1 += first
                parts.removeFirst()
            }
            out += parts.map { (i + 1, $0) }
            statement = parts.last ?? statement
        }
        return out.filter { $0.1.range(of: "[À-ỹđĐ]", options: .regularExpression) != nil }
    }

    func testEveryBackendMessageHasEnglishText() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/EZVIZBackend").path
        var checked = 0, missing: [String] = []
        for name in FileManager.default.enumerator(atPath: folder)!.compactMap({ $0 as? String }).sorted()
        where name.hasSuffix(".swift") && !Self.skipFiles.contains((name as NSString).lastPathComponent) {
            for (line, text) in literals(try String(contentsOfFile: folder + "/" + name, encoding: .utf8)) {
                if Self.data.contains(text) { continue }
                checked += 1
                if MessageText.english(text.hasSuffix(": ") ? text + "7" : text.trimmingCharacters(in: .whitespaces)).range(of: "[À-ỹđĐ]", options: .regularExpression) != nil { missing.append("\(name):\(line): \(text)") }
            }
        }
        XCTAssertGreaterThan(checked, 120)
        XCTAssertTrue(missing.isEmpty, "Thêm bản tiếng Anh vào MessageCatalog.swift:\n" + missing.joined(separator: "\n"))
    }
}
