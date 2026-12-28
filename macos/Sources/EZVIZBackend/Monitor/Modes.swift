import Foundation

/// Trong giờ mở cửa hay ngoài giờ, tính theo giờ xảy ra sự kiện (001 R12, 005, 010).
struct Modes {
    static let open = "customer_count", afterHours = "after_hours"
    /// Báo động phát hiện người hoặc chuyển động: vẫn lưu nhưng không gửi thông báo (005 §5).
    private static let detectionTypes: Set<Int> = [10000, 10002, 10013, 10014]
    private static let detectionWords = ["motion", "human", "person", "people", "body", "pir", "intrusion", "line crossing",
                                         "người", "chuyển động", "di chuyển", "xâm nhập", "vượt đường"]
    let config: Config
    let isClosed: (String) -> Bool

    func window(_ when: Date) -> String {
        let minute = ShopTime.secondOfDay(when) / 60
        let inHours = minute >= config.schedule.openStart && minute < config.schedule.openEnd
        return inHours && !isClosed(ShopTime.day(when)) ? Self.open : Self.afterHours
    }

    private func matches(_ types: AlarmTypes, _ code: Int) -> Bool {
        if case let .only(list) = types { return list.contains(code) }
        return true
    }

    func isAbnormal(_ type: Int, _ when: Date) -> Bool { window(when) == Self.afterHours && matches(config.abnormalTypes, type) }
    func isPerson(_ type: Int) -> Bool { matches(config.personTypes, type) }

    /// Không coi mọi loại là "người" khi `person_alarm_types = "all"`: chỉ mã đã biết, mã khai báo riêng, hoặc tên có từ khoá.
    func isDetection(_ type: Int?, _ name: String) -> Bool {
        if let type {
            if Self.detectionTypes.contains(type) { return true }
            if case let .only(list) = config.personTypes, list.contains(type) { return true }
        }
        let lower = name.lowercased()
        return Self.detectionWords.contains { lower.contains($0) }
    }

    func bounds(_ day: String) -> (start: Date, end: Date) {
        (ShopTime.at(day, minutes: config.schedule.openStart), ShopTime.at(day, minutes: config.schedule.openEnd))
    }

    func dailyJobDue(_ day: String, now: Date) -> Bool {
        now >= bounds(day).end.addingTimeInterval(Double(config.schedule.dailyJobDelayMinutes) * 60)
    }
}
