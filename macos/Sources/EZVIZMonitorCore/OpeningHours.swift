import Foundation

/// Giờ mở cửa ("HH:MM"–"HH:MM", theo múi giờ của config) để hiện "Đang mở cửa" hoặc "Ngoài giờ".
public struct OpeningHours: Equatable, Sendable {
    public var start: Int   // phút trong ngày
    public var end: Int
    public var timeZone: TimeZone

    public static let defaultTimeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!

    public init?(start: String, end: String, timeZone: String? = nil) {
        guard let a = Self.minutes(start), let b = Self.minutes(end), a != b else { return nil }
        self.start = a
        self.end = b
        self.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? Self.defaultTimeZone
    }

    /// Trong giờ mở cửa: [start, end). Giờ qua nửa đêm (vd 22:00–02:00) cũng được.
    public func contains(_ date: Date) -> Bool {
        let m = minuteOfDay(date)
        return start < end ? (m >= start && m < end) : (m >= start || m < end)
    }

    /// Hôm nay đã qua giờ đóng cửa: đặt nghỉ lúc này thì video hôm nay bị xoá ngay (010).
    public func isPastClosing(_ date: Date) -> Bool { minuteOfDay(date) >= end }

    /// "13:30".
    public var closingText: String { String(format: "%02d:%02d", end / 60, end % 60) }

    private func minuteOfDay(_ date: Date) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func minutes(_ s: String) -> Int? {
        let parts = s.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
}
