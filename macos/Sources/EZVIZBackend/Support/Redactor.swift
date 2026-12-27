import Foundation

/// Che secret trước khi in hay ghi log (001 FR-022): giá trị đã đăng ký và phần truy vấn của URL.
public enum Redactor {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var secrets: Set<String> = []
    private static let query = try! NSRegularExpression(pattern: #"(https?://[^\s?"']+)\?[^\s"']*"#)
    public static let mask = "***"

    public static func register(_ value: String?) {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), v.count >= 4 else { return }
        lock.withLock { _ = secrets.insert(v) }
    }

    public static func redact(_ text: String) -> String {
        let known = lock.withLock { secrets.sorted { $0.count > $1.count } }
        var out = text
        for secret in known { out = out.replacingOccurrences(of: secret, with: mask) }
        return query.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1?\(mask)")
    }

    /// Hiện secret dạng ****abcd.
    public static func tail(_ value: String) -> String { "****" + value.suffix(4) }
}
