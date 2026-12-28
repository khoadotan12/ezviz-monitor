import Foundation

/// Các thành phần dùng chung của tiến trình giám sát. Chỉ dùng trong một vòng lặp, không chia giữa các luồng.
struct Context {
    let config: Config
    let clock: Clock
    let state: StateStore
    let events: EventsLog
    let media: MediaStore
    let modes: Modes
    let client: EzvizClient
    let dispatcher: Dispatcher
    var freeGB: () -> Double?
}

enum Text {
    /// Một chữ số lẻ: "4.2".
    static func gb(_ value: Double) -> String { String(format: "%.1f", value) }
    static func mb(_ bytes: Int) -> String { String(format: "%.1f", Double(bytes) / 1_048_576) }
    /// "5" thay cho "5.0".
    static func short(_ value: Double) -> String { String(format: "%g", value) }
}
