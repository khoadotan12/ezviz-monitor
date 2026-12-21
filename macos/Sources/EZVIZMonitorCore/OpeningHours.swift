import Foundation

/// Giờ mở cửa ("HH:MM"–"HH:MM", theo múi giờ của config) để app tự bắt đầu giám sát.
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

    /// Mã ngày của đợt mở cửa chứa `date` (YYYY-MM-DD theo ngày bắt đầu mở cửa).
    /// Dùng để chỉ tự bắt đầu một lần cho mỗi đợt mở cửa.
    public func sessionKey(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var day = date
        if start > end, minuteOfDay(date) < end {
            day = cal.date(byAdding: .day, value: -1, to: date) ?? date
        }
        let c = cal.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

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

/// Quyết định có tự bắt đầu giám sát không (thuần, để test).
public enum AutoStartPolicy {
    /// - lastSession: đợt mở cửa đã tự bắt đầu gần nhất (để không tự bắt đầu lại sau khi backend lỗi).
    public static func shouldStart(now: Date, hours: OpeningHours?, isActive: Bool,
                                   hasWorkspace: Bool, launchAgentRunning: Bool,
                                   lastSession: String?) -> Bool {
        guard let hours, hasWorkspace, !isActive, !launchAgentRunning, hours.contains(now) else { return false }
        return hours.sessionKey(now) != lastSession
    }
}
