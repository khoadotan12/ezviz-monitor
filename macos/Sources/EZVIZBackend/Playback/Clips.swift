import Foundation

/// Một clip cần cắt quanh các lần camera thấy người (001 data-model.md §6).
struct ClipWindow: Equatable, Sendable {
    var start: Date
    var end: Date
    var alarmIDs: [String] = []
    var seconds: Double { end.timeIntervalSince(start) }
}

enum ClipPlan {
    typealias Span = (start: Date, end: Date)

    static func subtract(_ span: Span, _ covered: [Span]) -> [Span] {
        var parts = [span]
        for hole in covered { parts = PlaybackDownloader.subtract(parts, hole.start, hole.end) }
        return parts.filter { $0.end.timeIntervalSince($0.start) >= 1 }
    }

    /// Mỗi lần phát hiện trong [open, close) nằm trong ít nhất một clip, không clip nào quá `maxSeconds`,
    /// và clip mới không chồng lên khoảng đã có clip.
    static func windows(_ detections: [(at: Date, id: String)], open: Date, close: Date, _ s: ClipSettings, covered: [Span] = []) -> [ClipWindow] {
        let pre = Double(s.preSeconds), post = Double(s.postSeconds)
        let times = detections.filter { $0.at >= open && $0.at < close }.sorted { $0 < $1 }
        var merged: [ClipWindow] = []
        for (t, id) in times {
            if let last = merged.last, (t - pre).timeIntervalSince(last.end) < Double(s.mergeGapSeconds) {
                merged[merged.count - 1].end = max(last.end, t + post)
                merged[merged.count - 1].alarmIDs.append(id)
            } else {
                merged.append(ClipWindow(start: t - pre, end: t + post, alarmIDs: [id]))
            }
        }
        var out: [ClipWindow] = []
        for w in merged {
            for part in subtract((max(w.start, open - pre), min(w.end, close + post)), covered) {
                for at in stride(from: part.start, to: part.end, by: Double(s.maxSeconds)) {
                    let end = min(at + Double(s.maxSeconds), part.end)
                    out.append(ClipWindow(start: at, end: end, alarmIDs: times.filter { $0.at >= at && $0.at <= end && w.alarmIDs.contains($0.id) }.map(\.id)))
                }
            }
        }
        return out
    }
}

struct ClipError: Error, CustomStringConvertible {
    let description: String
    /// Thẻ nhớ (và cloud) không phát lại được, khác với lỗi nén.
    var unavailable = false
}

/// Nguồn clip, thay được trong test.
struct ClipSource {
    /// Lưu clip vào đường dẫn cho trước, trả về thời lượng thật.
    typealias Record = @Sendable (_ camera: Camera, _ window: ClipWindow, _ dest: String) async throws -> Double
    var available: () -> Bool
    /// Gọi một lần cho mỗi lượt cắt clip.
    var begin: () -> Record

    static func sdCard(client: EzvizClient, slots: StreamSlots, settings: ClipSettings) -> ClipSource {
        ClipSource(available: { FFmpeg.available }) {
            let session = PlaybackSession(client: client, slots: slots)
            return { try await save($0, $1, $2, client: client, session: session, settings: settings) }
        }
    }

    /// Lấy video phát lại qua cùng đường với tải thẻ nhớ: địa chỉ có chữ ký không nằm trong tham số ffmpeg (100 FR-S06).
    private static func save(_ camera: Camera, _ window: ClipWindow, _ dest: String, client: EzvizClient, session: PlaybackSession,
                             settings: ClipSettings) async throws -> Double {
        let fm = FileManager.default, work = NSTemporaryDirectory() + "ezviz-clip-" + UUID().uuidString
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(atPath: work) }
        let seconds = max(1, window.seconds.rounded()), enough = seconds / 2
        var raw: String?, problem = ""
        for source in (try? await client.status(serial: camera.serial, channel: camera.channel))?.cloudStatus == 1 ? [2, 3] : [2] {
            let path = "\(work)/source-\(source).flv"
            let got = try await session.save(camera, window.start, window.end, to: path, seconds: seconds, minimum: enough, source: source)
            if got.spans.reduce(0, { $0 + $1.end - $1.begin }) >= enough - 0.25 {
                raw = path
                break
            }
            problem = got.reason
        }
        guard let raw else { throw ClipError(description: "không ghi được video phát lại: \(problem)", unavailable: true) }
        let part = dest + ".part"
        let result = try await Tool.run("ffmpeg", [
            "-v", "error", "-nostdin", "-y", "-i", raw, "-map", "0:v:0", "-an", "-vf", "scale=-2:min(\(settings.height)\\,ih),fps=\(settings.fps)",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "28", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-f", "mp4", part,
        ], timeout: seconds * 4 + 120)
        guard result.code == 0, ((try? fm.attributesOfItem(atPath: part)[.size] as? Int) ?? 0) > 0 else {
            unlink(part)
            throw ClipError(description: "nén clip lỗi: \(result.code)")
        }
        let length = try await Tool.run("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", part], timeout: 30).output
        guard rename(part, dest) == 0 else { throw Files.posix() }
        if settings.keepSource { try? fm.moveItem(atPath: raw, toPath: (dest as NSString).deletingPathExtension + ".source.flv") }
        return Double(length.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil } ?? seconds
    }
}

/// Cắt các clip của một ngày trong Task riêng; vòng giám sát lấy kết quả bằng `take()` rồi tự ghi dữ liệu.
final class ClipJob: @unchecked Sendable {
    struct Made { let window: ClipWindow; let path: String; let seconds: Double?; var error = ""; var unavailable = false }
    private let lock = NSLock()
    private var made: [Made] = []
    private var ended = false
    private var task: Task<Void, Never>?
    let total: Int

    init(_ camera: Camera, _ windows: [(ClipWindow, path: String)], concurrent: Int, record: @escaping ClipSource.Record) {
        total = windows.count
        task = Task.detached { [self] in
            await withTaskGroup(of: Void.self) { group in
                for (i, item) in windows.enumerated() {
                    if i >= max(1, concurrent) { await group.next() }
                    group.addTask { await self.one(camera, item.0, item.path, record) }
                }
            }
            lock.withLock { ended = true }
        }
    }

    private func one(_ camera: Camera, _ window: ClipWindow, _ path: String, _ record: ClipSource.Record) async {
        var result = Made(window: window, path: path, seconds: nil)
        do {
            if Task.isCancelled { return }
            result = Made(window: window, path: path, seconds: try await record(camera, window, path))
        } catch {
            if Task.isCancelled { return }  // đang thoát: lần sau cắt lại
            result.error = Redactor.redact("\(error)")
            result.unavailable = (error as? ClipError)?.unavailable ?? false
        }
        lock.withLock { made.append(result) }
    }

    /// Các clip xong từ lần gọi trước, và đã hết việc chưa.
    func take() -> (made: [Made], ended: Bool) { lock.withLock { defer { made = [] }; return (made, ended) } }
    func wait() async { await task?.value }
    func cancel() { task?.cancel() }
}
