import Foundation

/// Giờ của quán: luôn là giờ Việt Nam, không theo múi giờ của Mac (005).
public enum ShopTime {
    public static let zoneName = "Asia/Ho_Chi_Minh"
    public static let zone = TimeZone(identifier: zoneName) ?? TimeZone(secondsFromGMT: 7 * 3600)!
    public static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = zone
        return c
    }()

    private static func parts(_ date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    /// ISO 8601 có offset, bỏ phần lẻ của giây: 2026-12-15T22:31:05+07:00.
    public static func iso(_ date: Date) -> String {
        let offset = zone.secondsFromGMT(for: date) / 60
        return naive(date) + String(format: "%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
    }

    static func naive(_ date: Date) -> String {
        let p = parts(date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", p.year!, p.month!, p.day!, p.hour!, p.minute!, p.second!)
    }

    public static func day(_ date: Date) -> String { String(naive(date).prefix(10)) }

    /// Phút trong ngày kèm giây, để so với giờ mở cửa.
    public static func secondOfDay(_ date: Date) -> Int {
        let p = parts(date)
        return p.hour! * 3600 + p.minute! * 60 + p.second!
    }

    /// Lệch ngày theo lịch từ một ngày YYYY-MM-DD.
    public static func shift(_ day: String, by days: Int) -> String {
        guard let start = date(day: day, minutes: 12 * 60),
              let moved = calendar.date(byAdding: .day, value: days, to: start) else { return day }
        return self.day(moved)
    }

    public static func date(day: String, minutes: Int) -> Date? {
        make(day + String(format: "T%02d:%02d:00", minutes / 60, minutes % 60))
    }

    /// Đọc ISO 8601; không có offset thì coi là giờ quán. Trả nil nếu ngày giờ không có thật.
    public static func parse(_ text: String) -> Date? {
        guard text.count >= 19 else { return nil }
        let head = String(text.prefix(19)).replacingOccurrences(of: " ", with: "T")
        guard let local = make(head) else { return nil }
        var rest = Substring(text.dropFirst(19))
        if rest.first == "." { rest = rest.dropFirst().drop(while: \.isNumber) }
        if rest.isEmpty { return local }
        if rest == "Z" { return local.addingTimeInterval(Double(zone.secondsFromGMT(for: local))) }
        let digits = rest.dropFirst().filter { $0 != ":" }
        guard let sign = rest.first, sign == "+" || sign == "-", digits.count == 4, let hhmm = Int(digits) else { return nil }
        let offset = (hhmm / 100 * 3600 + hhmm % 100 * 60) * (sign == "-" ? -1 : 1)
        return local.addingTimeInterval(Double(zone.secondsFromGMT(for: local) - offset))
    }

    /// "YYYY-MM-DDTHH:MM:SS" theo giờ quán, kiểm tra ngày giờ có thật.
    static func make(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count == 19 else { return nil }
        for (i, b) in bytes.enumerated() {
            let expected: UInt8? = [4: 45, 7: 45, 10: 84, 13: 58, 16: 58][i]
            if let expected { if b != expected { return nil } } else if b < 48 || b > 57 { return nil }
        }
        func n(_ from: Int, _ len: Int) -> Int { bytes[from..<from + len].reduce(0) { $0 * 10 + Int($1 - 48) } }
        var c = DateComponents()
        c.year = n(0, 4); c.month = n(5, 2); c.day = n(8, 2); c.hour = n(11, 2); c.minute = n(14, 2); c.second = n(17, 2)
        guard let date = calendar.date(from: c), naive(date) == text else { return nil }
        return date
    }

    public static func at(_ day: String, minutes: Int) -> Date { date(day: day, minutes: minutes) ?? .distantPast }

    static func hm(_ date: Date) -> String { String(naive(date).dropFirst(11).prefix(5)) }
    static func hms(_ date: Date) -> String { String(naive(date).dropFirst(11)) }
    /// "15/12"
    static func dm(_ date: Date) -> String { dm(day: day(date)) }
    static func dm(day: String) -> String { "\(day.suffix(2))/\(day.dropFirst(5).prefix(2))" }
    /// "15/12/2026"
    static func dmy(day: String) -> String { dm(day: day) + "/" + day.prefix(4) }
    /// Tên file ảnh: 2026-12-15_22-31-05.
    static func stamp(_ date: Date) -> String {
        naive(date).replacingOccurrences(of: "T", with: "_").replacingOccurrences(of: ":", with: "-")
    }

    /// "HH:MM", thêm giây nếu khác 0.
    public static func clock(_ date: Date) -> String {
        let t = naive(date).dropFirst(11)
        return t.hasSuffix(":00") ? String(t.prefix(5)) : String(t)
    }
}
