import Foundation

/// Đếm dữ liệu trong thư mục đưa cho ChatGPT. Chỉ đọc.
public struct DataFolder {
    public let path: String
    public init(_ path: String) { self.path = path }

    private static let snapshot = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})_(\d{2})-(\d{2})-(\d{2})(?:_\d+)?\.(?:jpe?g|png)$"#, options: .caseInsensitive)
    private static let playback = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9_-]+?_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})(?:_(?:partial|sample))?\.mp4$"#)

    /// Ngày YYYY-MM-DD của ảnh hoặc video lấy từ tên file; nil nếu không phải tên do app đặt.
    static func mediaDay(root: String, name: String) -> String? {
        let re = root == "snapshots" ? snapshot : playback
        guard let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        let g = (1..<m.numberOfRanges).map { String(name[Range(m.range(at: $0), in: name)!]) }
        let day = root == "snapshots" ? g[0] : "\(g[0])-\(g[1])-\(g[2])"
        let times = root == "snapshots" ? [Array(g[1...3])] : [Array(g[3...5]), Array(g[6...8])]
        for t in times where ShopTime.make("\(day)T\(t.joined(separator: ":"))") == nil { return nil }
        return day
    }

    /// Duyệt cây thư mục, không đi theo symlink. `visit` nhận tên file và kích thước.
    private static func walk(_ dir: String, skipHidden: Bool, _ visit: (String, Int) -> Void) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names {
            let full = dir + "/" + name
            var info = stat()
            guard lstat(full, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                if !(skipHidden && name.hasPrefix(".")) { walk(full, skipHidden: skipHidden, visit) }
                continue
            }
            var target = stat()
            if info.st_mode & S_IFMT == S_IFLNK, stat(full, &target) == 0, target.st_mode & S_IFMT == S_IFDIR { continue }
            visit(name, Int(info.st_size))
        }
    }

    public func storageBytes() -> Int {
        var total = 0
        Self.walk(path, skipHidden: false) { total += $1 }
        return total
    }

    /// Số ảnh và video: hôm nay, tổng, và của các ngày app sẽ hỏi dọn vào ngày mai (007, 008).
    public func mediaCounts(today: String, retentionDays: Int) -> [String: JSONValue] {
        let doomed = ShopTime.shift(today, by: 1 - retentionDays)
        var asked: Set<String> = [doomed]
        var out: [String: JSONValue] = ["delete_date": .string(doomed)]
        for root in ["snapshots", "playback"] {
            var days: [String] = []
            Self.walk(path + "/" + root, skipHidden: true) { name, _ in
                if let d = Self.mediaDay(root: root, name: name) { days.append(d) }
            }
            let old = days.filter { $0 <= doomed }
            out[root + "_today"] = .int(days.filter { $0 == today }.count)
            out[root + "_total"] = .int(days.count)
            out[root + "_delete_tomorrow"] = .int(old.count)
            asked.formUnion(old)
        }
        out["delete_days"] = .strings(asked.sorted())
        return out
    }

    /// Đếm dòng của một ngày trong events.jsonl; mỗi `id` chỉ tính dòng cuối. Dòng hỏng thì bỏ qua.
    public func todayCounts(_ day: String) -> [String: JSONValue] {
        var latest: [String: JSONValue] = [:]
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path + "/events.jsonl"), options: .mappedIfSafe) {
            let needle = Data("\"\(day)\"".utf8)
            for line in data.split(separator: 10) where line.range(of: needle) != nil {
                guard let r = try? JSONValue.parse(Data(line)), r["date"]?.string == day, let id = r["id"]?.string else { continue }
                latest[id] = r
            }
        }
        func count(_ match: (JSONValue) -> Bool) -> JSONValue { .int(latest.values.filter(match).count) }
        func isType(_ r: JSONValue, _ type: String) -> Bool { r["type"]?.string == type }
        return [
            "date": .string(day),
            "snapshots": count { isType($0, "scheduled") && $0["image_status"]?.string == "ok" },
            "events": count { isType($0, "event") },
            "business_events": count { isType($0, "event") && $0["window"]?.string == "customer_count" },
            "clips": count { isType($0, "video_clip") && $0["clip_status"]?.string == "ok" },
            "abnormal": count { $0["abnormal"] == .bool(true) },
        ]
    }

    /// Ảnh mới nhất của camera theo tên file.
    public func latestSnapshot(camera: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "\(path)/snapshots/\(camera)")) ?? []
        return names.filter { $0.hasSuffix(".jpg") }.max().map { "snapshots/\(camera)/\($0)" }
    }

    public func isFile(_ relative: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path + "/" + relative, isDirectory: &isDir) && !isDir.boolValue
    }

    /// Giờ chụp lấy từ tên file, không kèm múi giờ như bản Python.
    static func captureTime(_ relative: String?) -> String? {
        guard let relative else { return nil }
        let stem = ((relative as NSString).lastPathComponent as NSString).deletingPathExtension.split(separator: "_")
        guard stem.count >= 2 else { return nil }
        let text = "\(stem[0])T\(stem[1].replacingOccurrences(of: "-", with: ":"))"
        return ShopTime.make(text) == nil ? nil : text
    }

    public func freeGB() -> Double? { exactFreeGB().map { ($0 * 10).rounded() / 10 } }

    func exactFreeGB() -> Double? {
        var dir = path
        while !FileManager.default.fileExists(atPath: dir), dir != "/" { dir = (dir as NSString).deletingLastPathComponent }
        var info = statfs()
        guard statfs(dir, &info) == 0 else { return nil }
        return Double(info.f_bavail) * Double(info.f_bsize) / 1_073_741_824
    }
}
