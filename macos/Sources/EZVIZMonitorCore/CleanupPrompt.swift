import Foundation

/// Đề nghị dọn dữ liệu cũ backend gửi trong `state`. App hỏi người dùng; chưa đồng ý thì không file nào bị xoá (007).
public struct CleanupPrompt: Codable, Equatable, Sendable {
    public var id: String
    public var days: [String]
    public var snapshots: Int
    public var playback: Int
    public var bytes: Int64
    public var oldBefore: String
    public var oldLines: Int
    public var oldFiles: Int

    public init(id: String, days: [String], snapshots: Int, playback: Int, bytes: Int64, oldBefore: String,
                oldLines: Int, oldFiles: Int) {
        self.id = id
        self.days = days
        self.snapshots = snapshots
        self.playback = playback
        self.bytes = bytes
        self.oldBefore = oldBefore
        self.oldLines = oldLines
        self.oldFiles = oldFiles
    }

    public var title: String { L("Xoá dữ liệu cũ?", "Delete old data?") }
    public var confirmLabel: String { L("Xoá", "Delete") }
    public var cancelLabel: String { L("Huỷ", "Cancel") }

    public var message: String {
        var parts: [String] = []
        if !days.isEmpty {
            let list = DayText.list(days)
            parts.append(L("Ảnh và video ngày \(list): \(snapshots) ảnh, \(playback) video (\(ByteText.string(bytes))).",
                           "Photos and videos of \(list): \(plural(snapshots, "photo")), \(plural(playback, "video")) (\(ByteText.string(bytes)))."))
        }
        if oldLines > 0 || oldFiles > 0 {
            let day = DayText.short(oldBefore)
            parts.append(L("Nhật ký sự kiện và clip trước ngày \(day): \(oldLines) dòng, \(oldFiles) file.",
                           "Event records and clips before \(day): \(plural(oldLines, "line")), \(plural(oldFiles, "file"))."))
        }
        parts.append(L("Xoá rồi không khôi phục được. Bấm Huỷ thì app giữ nguyên và ngày mai hỏi lại.",
                       "Deleted data cannot be restored. If you cancel, nothing is deleted and the app asks again tomorrow."))
        return parts.joined(separator: "\n\n")
    }
}

public enum DayText {
    /// "2026-12-20" → "20/12"
    public static func short(_ day: String) -> String {
        let p = day.split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])" : day
    }

    /// Tối đa 5 ngày thì liệt kê hết; nhiều hơn thì ghi ngày đầu, ngày cuối và số ngày.
    public static func list(_ days: [String]) -> String {
        guard days.count > 5, let first = days.first, let last = days.last else {
            return days.map(short).joined(separator: ", ")
        }
        return "\(short(first)) – \(short(last)) (\(L("\(days.count) ngày", plural(days.count, "day"))))"
    }
}
