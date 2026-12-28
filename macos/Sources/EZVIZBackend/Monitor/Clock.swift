import Foundation

/// Đồng hồ thay được trong test.
class Clock: @unchecked Sendable {
    func now() -> Date { Date() }
    final var today: String { ShopTime.day(now()) }
    final var ms: Int { Int(now().timeIntervalSince1970 * 1000) }
}
