import Foundation

/// Một ảnh trong `data/snapshots/<camera>/YYYY-MM-DD_HH-MM-SS[_N].jpg`.
public struct SnapshotItem: Identifiable, Hashable, Sendable {
    public let camera: String
    public let url: URL
    public let date: String       // YYYY-MM-DD
    public let time: String       // HH:MM:SS
    public var id: URL { url }
    public var minuteOfDay: Int {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return parts.count >= 2 ? parts[0] * 60 + parts[1] : 0
    }
}

public struct GalleryQuery: Equatable, Sendable {
    public var date: String
    public var camera: String?          // nil = mọi camera
    public var fromMinute: Int          // 0...1439, tính cả hai đầu
    public var toMinute: Int

    public init(date: String, camera: String? = nil, fromMinute: Int = 0, toMinute: Int = 24 * 60 - 1) {
        self.date = date
        self.camera = camera
        self.fromMinute = fromMinute
        self.toMinute = toMinute
    }
}

public enum GalleryIndex {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})_(\d{2})-(\d{2})-(\d{2})(?:_\d+)?\.jpg$"#)

    public static func parse(camera: String, url: URL) -> SnapshotItem? {
        let name = url.lastPathComponent
        let range = NSRange(name.startIndex..., in: name)
        guard let m = pattern.firstMatch(in: name, range: range) else { return nil }
        func group(_ i: Int) -> String { String(name[Range(m.range(at: i), in: name)!]) }
        return SnapshotItem(camera: camera, url: url, date: group(1), time: "\(group(2)):\(group(3)):\(group(4))")
    }

    public static func cameras(dataDir: URL) -> [String] {
        let root = dataDir.appendingPathComponent("snapshots", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &isDir)
                && isDir.boolValue
        }.sorted()
    }

    /// Ảnh khớp bộ lọc, mới nhất trước. Chỉ đọc tên file, không mở ảnh.
    public static func scan(dataDir: URL, query: GalleryQuery) -> [SnapshotItem] {
        let root = dataDir.appendingPathComponent("snapshots", isDirectory: true)
        let cams = query.camera.map { [$0] } ?? cameras(dataDir: dataDir)
        var items: [SnapshotItem] = []
        let prefix = query.date + "_"
        for cam in cams {
            let folder = root.appendingPathComponent(cam, isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(prefix) {
                guard let item = parse(camera: cam, url: folder.appendingPathComponent(name)) else { continue }
                let minute = item.minuteOfDay
                if minute >= query.fromMinute && minute <= query.toMinute { items.append(item) }
            }
        }
        return items.sorted { ($0.time, $0.url.lastPathComponent) > ($1.time, $1.url.lastPathComponent) }
    }
}
