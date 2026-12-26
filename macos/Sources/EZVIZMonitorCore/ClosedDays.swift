import Foundation

/// Các ngày quán nghỉ liền nhau, gộp thành một khoảng để hiển thị (010). Ngày viết dạng YYYY-MM-DD.
public struct ClosedRange: Equatable, Identifiable, Sendable {
    public var days: [String]
    public var id: String { days[0] }

    /// "26/12" hoặc "01/01 – 03/01"
    public var text: String {
        days.count == 1 ? DayText.short(days[0]) : "\(DayText.short(days[0])) – \(DayText.short(days[days.count - 1]))"
    }

    /// Gộp các ngày liền nhau. Ngày sai định dạng thì bỏ qua.
    public static func group(_ days: [String]) -> [ClosedRange] {
        var out: [ClosedRange] = []
        var previous: Date?
        for day in Set(days).sorted() {
            guard let date = date(day) else { continue }
            if let p = previous, calendar.dateComponents([.day], from: p, to: date).day == 1 {
                out[out.count - 1].days.append(day)
            } else {
                out.append(ClosedRange(days: [day]))
            }
            previous = date
        }
        return out
    }

    /// Mọi ngày từ `from` tới `to` (đảo ngược cũng được), theo lịch của máy vì đó là ngày người dùng thấy khi chọn.
    public static func days(from: Date, to: Date, calendar local: Calendar = .current) -> [String] {
        var day = local.startOfDay(for: min(from, to))
        let last = local.startOfDay(for: max(from, to))
        var out: [String] = []
        while day <= last, out.count <= 366 {
            let c = local.dateComponents([.year, .month, .day], from: day)
            out.append(String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0))
            guard let next = local.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func date(_ day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}
