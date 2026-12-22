import Foundation

public enum TimeText {
    private static let withZone: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    /// ISO 8601 có hoặc không có múi giờ (không có thì hiểu là giờ máy).
    public static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        return withZone.date(from: text) ?? local.date(from: String(text.prefix(19)))
    }

    /// "14:05:03" nếu cùng ngày với `now`, ngược lại "16/12 14:05".
    public static func short(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm:ss" : "dd/MM HH:mm"
        return f.string(from: date)
    }

    /// "2 giờ 05 phút", "3 phút 20 giây", "45 giây".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60, sec = s % 60
        if LanguageStore.shared.current == .en {
            if d > 0 { return "\(plural(d, "day")) \(h) h" }
            if h > 0 { return String(format: "%d h %02d min", h, m) }
            return m > 0 ? "\(m) min \(sec) s" : "\(sec) s"
        }
        if d > 0 { return "\(d) ngày \(h) giờ" }
        if h > 0 { return String(format: "%d giờ %02d phút", h, m) }
        if m > 0 { return "\(m) phút \(sec) giây" }
        return "\(sec) giây"
    }

    /// Chu kỳ chụp: "60 giây", "15 phút", "Tắt".
    public static func interval(_ seconds: Int) -> String {
        if seconds <= 0 { return L("Tắt", "Off") }
        if seconds % 3600 == 0 { return L("\(seconds / 3600) giờ", plural(seconds / 3600, "hour")) }
        if seconds % 60 == 0 && seconds >= 120 { return L("\(seconds / 60) phút", "\(seconds / 60) min") }
        return L("\(seconds) giây", "\(seconds) s")
    }

    /// "HH:mm" → phút trong ngày.
    public static func minutes(_ hhmm: String) -> Int? {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]) else { return nil }
        return p[0] * 60 + p[1]
    }

    public static func hhmm(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

public enum ByteText {
    public static func string(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(LanguageStore.shared.current.locale))
    }
}
