import Foundation

/// App mở là giám sát, bất kể giờ nào; backend lỗi thì tự thử lại, giãn dần (thuần, để test).
public struct AutoStartPolicy: Equatable, Sendable {
    public private(set) var failures = 0
    public private(set) var retryAt: Date?
    private var startedAt: Date?

    /// Chờ trước lần thử lại thứ 1, 2, 3; từ lần thứ 3 giữ nguyên.
    public static let delays: [TimeInterval] = [60, 300, 900]
    /// Chạy ổn được chừng này rồi mới lỗi thì tính lại từ đầu.
    public static let stableRun: TimeInterval = 600

    public init() {}

    public func shouldStart(now: Date, isActive: Bool, hasWorkspace: Bool, launchAgentRunning: Bool) -> Bool {
        guard hasWorkspace, !isActive, !launchAgentRunning else { return false }
        return retryAt.map { now >= $0 } ?? true
    }

    public mutating func started(at now: Date) { startedAt = now }

    public mutating func failed(at now: Date) {
        if let startedAt, now.timeIntervalSince(startedAt) >= Self.stableRun { failures = 0 }
        startedAt = nil
        failures += 1
        retryAt = now.addingTimeInterval(Self.delays[min(failures, Self.delays.count) - 1])
    }

    /// Xoá lịch chờ, để lần kiểm tra tới bắt đầu ngay (đổi cài đặt, đổi thư mục, Mac thức dậy).
    public mutating func reset() { self = AutoStartPolicy() }
}
