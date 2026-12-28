import Foundation

/// Đề nghị đã đổi (sang ngày mới, đã trả lời) trong lúc hộp thoại còn mở.
struct StalePrompt: Error, CustomStringConvertible { let description = "Danh sách cần dọn đã đổi, app sẽ hỏi lại" }

/// Dọn dữ liệu cũ mỗi ngày một lần, chỉ khi người dùng đồng ý trong app (007, 008).
///
/// Mỗi lần hỏi gồm mọi ngày còn file từ N-4 trở về trước. Đồng ý thì xoá đúng những file đã liệt kê lúc hỏi;
/// huỷ thì hôm sau hỏi lại; không trả lời thì đề nghị vẫn chờ và qua ngày mới được thay bằng đề nghị mới.
final class Cleanup {
    private static let log = Log("retention")
    struct Prompt {
        let day: String
        let media: MediaCleanup.Found
        let cutoff: String
        let oldLines: Int
        let oldFiles: Int

        private var snapshots: Int { media.files.filter { $0.hasPrefix("snapshots/") }.count }
        var id: String { "\(day)|\(media.days.sorted().joined(separator: ","))|\(media.files.count)|\(media.bytes)|\(oldLines)|\(oldFiles)" }
        var payload: JSONValue {
            .object(["id": .string(id), "days": .strings(media.days.sorted()), "snapshots": .int(snapshots),
                     "playback": .int(media.files.count - snapshots), "bytes": .int(media.bytes), "old_before": .string(cutoff),
                     "old_lines": .int(oldLines), "old_files": .int(oldFiles)])
        }
    }

    private let c: Context
    private let media: MediaCleanup
    private(set) var prompt: Prompt?

    init(_ context: Context, busy: @escaping (String) -> Bool = { _ in false }) {
        c = context
        media = MediaCleanup(dataDir: context.config.dataDir, busy: busy)
    }

    private func oldData(_ day: String) -> OldData {
        OldData(dataDir: c.config.dataDir, events: c.events, today: day, days: c.config.retentionDays)
    }

    /// Lập đề nghị dọn của hôm nay nếu chưa hỏi. Không xoá gì.
    func check() throws {
        let today = c.clock.today
        if try c.state.lastMediaCleanup() == today { prompt = nil; return }
        if prompt?.day == today { return }
        let target = ShopTime.shift(today, by: -c.config.mediaRetentionDays)
        let found = media.scan { $0 <= target }
        let old = oldData(today), listed = Set(found.files)
        let extra = old.files().filter { !listed.contains($0) }.count, lines = old.lines()
        guard !found.files.isEmpty || extra > 0 || lines > 0 else {
            prompt = nil
            try c.state.setLastMediaCleanup(today)
            return
        }
        prompt = Prompt(day: today, media: found, cutoff: old.cutoff, oldLines: lines, oldFiles: extra)
        Self.log.info("Chờ bạn xác nhận dọn dữ liệu cũ: \(found.files.count + extra) file (\(Text.mb(found.bytes)) MB)")
    }

    func answer(_ id: String, confirm: Bool) throws -> Int {
        guard let asked = prompt, asked.id == id else { throw StalePrompt() }
        // Trả lời xong là hết lượt của ngày đã hỏi, kể cả khi xoá lỗi: không hỏi dồn dập.
        prompt = nil
        try c.state.setLastMediaCleanup(asked.day)
        guard confirm else {
            Self.log.info("Bạn chọn chưa dọn dữ liệu cũ; ngày mai app hỏi lại")
            return 0
        }
        // Quét lại để bỏ qua file vừa bị ghi hoặc đang tải kể từ lúc hỏi.
        let listed = Set(asked.media.files)
        var now = media.scan { asked.media.days.contains($0) }
        now.files = now.files.filter(listed.contains)
        return media.delete(now) + (try oldData(asked.day).delete())
    }
}
