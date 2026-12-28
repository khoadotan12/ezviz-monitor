import Foundation

/// Tải video thẻ nhớ theo đoạn 5 phút vào `playback/<camera>/<ngày>/` (003, 005), dùng chung cho tải tay và tự tải.
struct PlaybackDownloader {
    typealias Interval = (start: Date, end: Date)
    /// `running`, `partial`, `segment` hoặc `gap`; câu cho người dùng; tiến độ 0…1.
    typealias Report = @Sendable (_ phase: String, _ message: String, _ progress: Double) -> Void

    struct Outcome {
        let start: Date, end: Date
        /// Có file mới được lưu.
        let new: Bool
        var missing: [Interval] = []
        var reason = ""
        var ok: Bool { missing.isEmpty }
    }
    /// Vẫn còn thiếu sau lần đầu và các lần thử lại.
    private struct Missing: Error { let intervals: [Interval]; let reason: String }

    static let chunk: TimeInterval = 5 * 60
    static let retries = 3
    /// Thư mục tạm không đổi lâu hơn chừng này là của tiến trình đã bị giết.
    static let staleWork: TimeInterval = 30 * 60

    let session: PlaybackSession
    let camera: Camera
    let folder: String
    let minFreeGB: Double
    let report: Report

    static func chunks(_ start: Date, _ end: Date) throws -> [Interval] {
        guard end > start, ShopTime.day(start) == ShopTime.day(end) else {
            throw PlaybackError("Chọn giờ kết thúc sau giờ bắt đầu trong cùng ngày.")
        }
        return stride(from: start, to: end, by: chunk).map { ($0, min($0 + chunk, end)) }
    }

    static func range(_ span: Interval) -> String { "\(ShopTime.hms(span.start))–\(ShopTime.hms(span.end))" }

    static func subtract(_ all: [Interval], _ begin: Date, _ finish: Date) -> [Interval] {
        all.flatMap { p -> [Interval] in
            if finish <= p.start || begin >= p.end { return [p] }
            return (p.start < begin ? [(p.start, begin)] : []) + (finish < p.end ? [(finish, p.end)] : [])
        }
    }

    static func prepare(_ folder: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        removeStaleWork(folder)
    }

    static func removeStaleWork(_ folder: String, now: Date = Date()) {
        let fm = FileManager.default
        func modified(_ path: String) -> Date? { try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date }
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(".download-") {
            let work = folder + "/" + name
            guard (try? fm.attributesOfItem(atPath: work)[.type] as? FileAttributeType) == .typeDirectory else { continue }
            let inside = ((try? fm.contentsOfDirectory(atPath: work)) ?? []).map { work + "/" + $0 }
            guard let newest = ([work] + inside).compactMap(modified).max(), now.timeIntervalSince(newest) > staleWork else { continue }
            try? fm.removeItem(atPath: work)
        }
    }

    // MARK: nhiều đoạn

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private let d: PlaybackDownloader, parts: [Interval], total: Double
        private var done: [Double], finished = 0, last: TimeInterval = 0
        private(set) var wrote: Set<Int> = []

        init(_ downloader: PlaybackDownloader, _ parts: [Interval]) {
            d = downloader
            self.parts = parts
            done = Array(repeating: 0, count: parts.count)
            total = parts.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
        }

        func hasWritten(_ i: Int) -> Bool { lock.withLock { wrote.contains(i) } }

        func update(_ i: Int, _ action: String, _ fraction: Double, _ phase: String = "running") {
            lock.withLock {
                let part = parts[i]
                done[i] = max(done[i], part.end.timeIntervalSince(part.start) * fraction)
                if phase == "partial" { wrote.insert(i) }
                if phase == "segment" || phase == "gap" { finished += 1 }
                let now = ProcessInfo.processInfo.systemUptime, active = d.session.active
                if phase == "running", now - last < 0.3 { return }
                last = now
                var status = "\(finished)/\(parts.count) đoạn · \(active)/\(d.session.limit) luồng"
                if active > 0 { status += " · yêu cầu \(d.session.speed)×" }
                let plain = phase == "running" && action == "Đang tải" && active > 0
                let label = d.camera.name + (plain ? "" : " · " + PlaybackDownloader.range(part))
                d.report(phase, "\(action) · \(label) · \(status)", done.reduce(0, +) / total)
            }
        }
    }

    /// Tải các đoạn với số luồng giới hạn. Đoạn thiếu không làm dừng các đoạn khác.
    func run(_ parts: [Interval]) async throws -> [Outcome] {
        let progress = Progress(self, parts)
        return try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0, pending = 0, out: [(Int, Outcome)] = []
            while pending > 0 || next < parts.count {
                while pending < session.limit, next < parts.count {
                    let i = next
                    group.addTask { (i, try await segment(i, parts[i], progress)) }
                    next += 1
                    pending += 1
                }
                if let result = try await group.next() { out.append(result) }
                pending -= 1
            }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func segment(_ i: Int, _ part: Interval, _ progress: Progress) async throws -> Outcome {
        try Task.checkCancellation()
        progress.update(i, "Kiểm tra", 0)
        let stamp = Self.fileStamp(part)
        do {
            let (action, seconds, new) = try await record(part, "\(folder)/\(camera.name)_\(stamp).mp4") { progress.update(i, $0, $1, $2) }
            progress.update(i, "\(action) (\(Text.gb(seconds))s)", 1, "segment")
            return Outcome(start: part.start, end: part.end, new: new || progress.hasWritten(i))
        } catch {
            let missing: [Interval], reason: String
            if let error = error as? Missing {
                missing = error.intervals
                reason = "Đã thử lại \(Self.retries) lần. Bỏ qua \(missing.map(Self.range).joined(separator: ", ")). \(error.reason)"
            } else if let error = error as? PlaybackError {
                (missing, reason) = ([part], error.description)
            } else { throw error }
            progress.update(i, reason, 1, "gap")
            return Outcome(start: part.start, end: part.end, new: progress.hasWritten(i), missing: missing, reason: reason)
        }
    }

    private static func fileStamp(_ p: Interval) -> String {
        func digits(_ text: String) -> String { text.filter(\.isNumber) }
        return "\(digits(ShopTime.day(p.start)))_\(digits(ShopTime.hms(p.start)))-\(digits(ShopTime.hms(p.end)))"
    }

    // MARK: một đoạn

    private func record(_ part: Interval, _ dest: String,
                        _ report: @escaping (_ action: String, _ fraction: Double, _ phase: String) -> Void) async throws -> (String, Double, new: Bool) {
        let (start, end) = part, seconds = end.timeIntervalSince(start)
        let midnight = ShopTime.at(ShopTime.day(start), minutes: 0)
        let lead = min(4, start.timeIntervalSince(midnight)), tail = min(4, max(0, midnight.addingTimeInterval(86_399).timeIntervalSince(end)))
        if FileManager.default.fileExists(atPath: dest) {
            let old: (codec: String, duration: Double)
            do { old = try await session.tools.info(dest) } catch is Tool.Timeout {
                throw PlaybackError("Không kiểm tra được file cũ. Giữ nguyên file này.")
            }
            if old.codec == "h264", old.duration >= seconds + lead + tail - 0.5 { return ("Đã có", old.duration, false) }
            throw PlaybackError("File trùng tên chưa đủ thời lượng. Hãy đổi tên file cũ.")
        }
        var missing = [part]
        for saved in try await savedParts(dest, part) { missing = Self.subtract(missing, saved.start, saved.end) }
        if missing.isEmpty { return ("Đã có các phần", seconds, false) }
        func done() -> Double { 1 - missing.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / seconds }

        var reason = ""
        for attempt in 0...Self.retries {
            if attempt > 0 {
                report("Thử lại \(attempt)/\(Self.retries)", done(), "running")
                try await Task.sleep(for: .seconds(session.retryDelay(attempt)))
            }
            // Mỗi vòng chỉ xin lại chỗ còn thiếu.
            for hole in missing {
                if (DataFolder(folder).exactFreeGB() ?? 0) < minFreeGB + 1 {
                    throw PlaybackError("Không đủ chỗ trống để tải và chuyển đổi video.")
                }
                let work = try Self.workFolder(in: folder)
                defer { try? FileManager.default.removeItem(atPath: work) }
                let source = work + "/source.flv", base = done(), weight = hole.end.timeIntervalSince(hole.start) / seconds
                let action = attempt == 0 ? "Đang tải" : "Thử lại \(attempt)/\(Self.retries)"
                let got = try await session.download(camera, hole.start, hole.end, to: source) { report(action, base + weight * $0 * 0.94, "running") }
                if !got.reason.isEmpty { reason = got.reason }
                let whole = got.reason.isEmpty && hole == part
                for (i, span) in got.spans.enumerated() {
                    // Phần đệm vẫn nằm trong file, nhưng chỉ tính những giây trọn vẹn trong đoạn cần lấy.
                    let begin = max(hole.start, got.origin + span.begin.rounded(.up)), finish = min(hole.end, got.origin + span.end.rounded(.down))
                    if begin >= finish { continue }
                    // Lượt tải bù hỏng có thể lặp lại đúng vài giây đệm: đừng thu hẹp chỗ thiếu vì phần trùng đó.
                    if !got.reason.isEmpty, finish.timeIntervalSince(begin) <= PlaybackSession.padding,
                       (begin == hole.start && hole.start > start) || (finish == hole.end && hole.end < end) { continue }
                    let made = "\(work)/part-\(i).mp4"
                    let out = whole ? dest : "\(folder)/\(camera.name)_\(Self.fileStamp((begin, finish)))_partial.mp4"
                    report("Đang chuyển sang MP4", done(), "running")
                    let length: Double
                    do {
                        length = try await session.encoders.hold {
                            whole ? try await session.tools.convert(source, to: made, seconds: got.seconds, span: nil)
                                : try await session.tools.convert(source, to: made, seconds: span.end - span.begin, span: span)
                        }
                    } catch let error as PlaybackError {
                        reason = error.description
                        continue
                    } catch is Tool.Timeout {
                        reason = "Chuyển video quá hạn."
                        continue
                    }
                    try Task.checkCancellation()
                    // link() không bao giờ ghi đè file đã có.
                    if link(made, out) != 0 {
                        guard errno == EEXIST else { throw Files.posix() }
                        reason = "File trùng tên, giữ nguyên bản đã lưu."
                        continue
                    }
                    if whole { return ("Đã lưu", length, true) }
                    missing = Self.subtract(missing, begin, finish)
                    report("Đã giữ \(Self.range((begin, finish)))", done(), "partial")
                }
            }
            if missing.isEmpty { return ("Đã lưu các phần", seconds, true) }
        }
        throw Missing(intervals: missing, reason: reason)
    }

    private static func workFolder(in folder: String) throws -> String {
        var template = Array((folder + "/.download-XXXXXXXX").utf8CString)
        guard mkdtemp(&template) != nil else { throw Files.posix() }
        return String(cString: template)
    }

    /// MP4 đã kiểm tra và phủ một phần của đoạn: file `_partial` và file tải tay có mốc giờ khác.
    private func savedParts(_ dest: String, _ part: Interval) async throws -> [Interval] {
        let day = ShopTime.day(part.start), prefix = "\(camera.name)_\(day.filter(\.isNumber))_"
        var out: [Interval] = []
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        where name.hasPrefix(prefix) && name.hasSuffix(".mp4") && name != (dest as NSString).lastPathComponent {
            let path = folder + "/" + name
            guard (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeRegular else { continue }
            var stem = name.dropFirst(prefix.count).dropLast(4)
            if stem.hasSuffix("_partial") { stem = stem.dropLast(8) }
            let times = stem.split(separator: "-", omittingEmptySubsequences: false).map(Array.init)
            // File mẫu và tên lạ không bao giờ tính là đã có.
            guard times.count == 2, times.allSatisfy({ $0.count == 6 && $0.allSatisfy(\.isNumber) }) else { continue }
            func time(_ t: [Character]) -> Date? { ShopTime.make("\(day)T\(String(t[0..<2])):\(String(t[2..<4])):\(String(t[4..<6]))") }
            guard let a = time(times[0]), let b = time(times[1]), a < b, a < part.end, b > part.start else { continue }
            do {
                let (codec, duration) = try await session.tools.info(path)
                if codec == "h264", duration >= b.timeIntervalSince(a) - 0.5 { out.append((a, b)) }
            } catch is PlaybackError { continue } catch is Tool.Timeout { continue }
        }
        return out
    }
}
