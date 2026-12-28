import Foundation

/// Tìm và xoá ảnh, video đã tải theo ngày (005 §4, 008). Chỉ đụng tới file do app đặt tên trong `snapshots/` và `playback/`;
/// bỏ qua file đang ghi, thư mục đang tải, tên lạ và symlink. Không bao giờ xoá gì trên thẻ nhớ camera.
struct MediaCleanup {
    private static let log = Log("retention")
    static let roots = ["snapshots", "playback"]
    static let recentWrite: TimeInterval = 15 * 60

    let dataDir: String
    /// Thư mục (tương đối) đang có lượt tải.
    var busy: (String) -> Bool = { _ in false }

    struct Found {
        var files: [String] = []  // tương đối với thư mục dữ liệu
        var days: Set<String> = []
        var bytes = 0
        var folders: [String] = []
        var allDays: Set<String> = []  // mọi ngày có file, kể cả chưa tới lượt
    }

    private func info(_ relative: String) -> stat? {
        var s = stat()
        return lstat(dataDir + "/" + relative, &s) == 0 ? s : nil
    }

    /// `savedBefore`: chỉ lấy file lưu trước lúc đó, thay cho luật bỏ qua file vừa ghi trong 15 phút.
    func scan(roots: [String] = roots, savedBefore: Date? = nil, day wanted: (String) -> Bool) -> Found {
        var out = Found()
        func walk(_ root: String, _ folder: String) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dataDir + "/" + folder)) ?? [] where !name.hasPrefix(".") {
                let path = folder + "/" + name
                guard let s = info(path) else { continue }
                if s.st_mode & S_IFMT == S_IFDIR {
                    out.folders.append(path)
                    walk(root, path)
                    continue
                }
                guard s.st_mode & S_IFMT == S_IFREG, let day = DataFolder.mediaDay(root: root, name: name) else { continue }
                out.allDays.insert(day)
                guard wanted(day), !busy(folder) else { continue }
                let saved = Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
                if let savedBefore { if saved > savedBefore { continue } } else if Date().timeIntervalSince(saved) < Self.recentWrite { continue }
                out.files.append(path)
                out.bytes += Int(s.st_size)
                out.days.insert(day)
            }
        }
        for root in roots where info(root).map({ $0.st_mode & S_IFMT == S_IFDIR }) ?? false { walk(root, root) }
        out.files.sort()
        return out
    }

    /// Xoá các file đã liệt kê rồi dọn thư mục ngày bị rỗng. Trả về số file không còn nữa.
    @discardableResult
    func delete(_ found: Found, quiet: Bool = false) -> Int {
        var gone = 0
        for file in found.files {
            if unlink(dataDir + "/" + file) == 0 || errno == ENOENT { gone += 1 } else {
                Self.log.warning("Không xoá được \((file as NSString).lastPathComponent): \(String(cString: strerror(errno)))")
            }
        }
        // rmdir chỉ thành công khi rỗng; giữ thư mục của camera.
        for folder in found.folders.sorted(by: >) where folder.split(separator: "/").count > 2 && !busy(folder) { rmdir(dataDir + "/" + folder) }
        if gone > 0, !quiet {
            Self.log.info("Dọn ảnh và video ngày \(found.days.sorted().joined(separator: ", ")): xoá \(gone) file (\(Text.mb(found.bytes)) MB)")
        }
        return gone
    }
}

/// Dữ liệu quá `retention_days`: dòng `events.jsonl`, ảnh và clip (001 FR-020).
struct OldData {
    private static let log = Log("monitor.retention")
    private static let stamp = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})_\d{2}-\d{2}-\d{2}"#)
    let dataDir: String
    let events: EventsLog
    /// Ngày cũ nhất còn giữ, tính cả hôm nay là `days` ngày.
    let cutoff: String

    init(dataDir: String, events: EventsLog, today: String, days: Int) {
        self.dataDir = dataDir
        self.events = events
        cutoff = ShopTime.shift(today, by: 1 - days)
    }

    private func keep(_ r: Record) -> Bool { (r.text("date") ?? "9999-99-99") >= cutoff }
    func lines() -> Int { events.countLines { !keep($0) } }

    func files() -> [String] {
        ["snapshots", "clips"].flatMap { root -> [String] in
            guard let all = FileManager.default.enumerator(atPath: dataDir + "/" + root) else { return [] }
            return all.compactMap { item in
                guard let relative = item as? String, all.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { return nil }
                let name = (relative as NSString).lastPathComponent
                guard let m = Self.stamp.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                      String(name[Range(m.range(at: 1), in: name)!]) < cutoff else { return nil }
                return root + "/" + relative
            }
        }.sorted()
    }

    /// Bỏ dòng trước, xoá file sau: không bao giờ có dòng trỏ tới file đã xoá.
    func delete() throws -> Int {
        let dropped = try events.rewrite(keep: keep)
        let old = files()
        for file in old { unlink(dataDir + "/" + file) }
        for root in ["snapshots", "clips"] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dataDir + "/" + root)) ?? [] { rmdir("\(dataDir)/\(root)/\(name)") }
        }
        if dropped > 0 || !old.isEmpty { Self.log.info("Dọn dữ liệu trước \(cutoff): \(dropped) dòng, \(old.count) file") }
        return old.count
    }
}
