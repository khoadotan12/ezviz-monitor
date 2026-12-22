import Foundation
import Observation
import os

/// Ngôn ngữ giao diện. Tin Telegram, thông báo macOS, file log và README cho ChatGPT luôn là tiếng Việt.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case vi, en

    public var id: String { rawValue }

    /// Tên hiện trong ô chọn: luôn viết bằng chính ngôn ngữ đó.
    public var name: String { self == .vi ? "Tiếng Việt" : "English" }

    /// Cả hai đều dùng giờ 24h và ngày/tháng, chỉ khác chữ.
    public var locale: Locale { Locale(identifier: self == .vi ? "vi_VN" : "en_GB") }

    /// Giá trị lưu trong UserDefaults; chưa chọn hoặc lạ thì là tiếng Việt.
    public init(stored: String?) { self = stored.flatMap(AppLanguage.init(rawValue:)) ?? .vi }
}

/// Ngôn ngữ đang dùng. View nào gọi `L` trong body thì tự vẽ lại khi đổi ngôn ngữ.
@Observable
public final class LanguageStore: @unchecked Sendable {
    public static let shared = LanguageStore()

    @ObservationIgnored private let value = OSAllocatedUnfairLock(initialState: AppLanguage.vi)

    public var current: AppLanguage {
        get {
            access(keyPath: \.current)
            return value.withLock { $0 }
        }
        set { withMutation(keyPath: \.current) { value.withLock { $0 = newValue } } }
    }
}

/// Chữ trên giao diện: luôn viết đủ hai bản cạnh nhau nên không thể thiếu bản dịch.
public func L(_ vi: String, _ en: String) -> String {
    LanguageStore.shared.current == .vi ? vi : en
}

/// "1 photo", "3 photos".
public func plural(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
