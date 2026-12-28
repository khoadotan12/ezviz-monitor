import Foundation

/// Kết quả cắt clip của một ngày. Ghi clip bằng ffmpeg sẽ có ở bước 3 (T041).
struct ClipResult {
    var total = 0
    var done = 0
    var failed = 0
    var fallback: String?
}

/// Việc sau giờ đóng cửa: clip, bản ghi `coverage` của ngày (001 US7, 010, 012).
final class DailyJob {
    typealias Span = (start: Date, end: Date)
    typealias Clips = (_ day: String, _ camera: Camera) async throws -> ClipResult
    private static let log = Log("monitor.daily")
    private static let maxAttempts = 3
    private static let retryAfter: TimeInterval = 30 * 60
    private static let lookbackDays = 7

    private let c: Context
    private let clips: Clips?
    init(_ context: Context, clips: Clips? = nil) { c = context; self.clips = clips }

    private func later() -> JSONValue { .string(ShopTime.iso(c.clock.now().addingTimeInterval(Self.retryAfter))) }

    /// Ngày còn `running` do tiến trình trước dừng giữa chừng: tính là một lượt thất bại.
    func recover() throws {
        for job in try c.state.dayJobs() where job.text("clips_status") == "running" {
            let attempts = (job["attempts"]?.looseInt ?? 0) + 1, again = attempts < Self.maxAttempts
            try c.state.updateDayJob(job.text("date") ?? "", camera: job.text("camera") ?? "", [
                "attempts": .int(attempts), "clips_status": .string(again ? "partial" : "done"),
                "next_attempt_at": again ? .string(ShopTime.iso(c.clock.now())) : .null,
            ])
        }
    }

    private func dueDay(_ camera: Camera) throws -> String? {
        let now = c.clock.now(), first = try c.state.firstRunDate()
        for back in stride(from: Self.lookbackDays - 1, through: 0, by: -1) {
            let day = ShopTime.shift(ShopTime.day(now), by: -back)
            guard day >= first, c.modes.dailyJobDue(day, now: now) else { continue }
            guard let job = try c.state.dayJob(day, camera: camera.name) else { return day }
            let status = job.text("clips_status")
            if status == "pending" { return day }
            if status == "partial", (job["attempts"]?.looseInt ?? 0) < Self.maxAttempts,
               job.time("next_attempt_at").map({ $0 <= now }) ?? true { return day }
        }
        return nil
    }

    /// Đổi ngày nghỉ sau khi đã ghi coverage: ghi lại, dòng cuối của cùng `id` là dòng đúng.
    func closedChanged(_ days: [String]) throws {
        guard let door = c.config.doorCamera else { return }
        for day in days where try c.state.dayJob(day, camera: door.name) != nil {
            try c.state.updateDayJob(day, camera: door.name, ["clips_status": .string("pending"), "attempts": .int(0), "next_attempt_at": .null])
        }
    }

    func tick() async throws {
        guard let door = c.config.doorCamera, let day = try dueDay(door) else { return }
        do { try await run(day, door) } catch {
            if Task.isCancelled { return }  // đang thoát: lần chạy sau `recover()` tính lượt này
            Self.log.error("Job buổi sáng ngày \(day) lỗi: \(error)")
            try c.state.updateDayJob(day, camera: door.name, ["clips_status": .string("partial"), "next_attempt_at": later()])
        }
    }

    private func run(_ day: String, _ camera: Camera) async throws {
        let now = JSONValue.string(ShopTime.iso(c.clock.now()))
        if c.modes.isClosed(day) {
            try c.state.updateDayJob(day, camera: camera.name, [
                "clips_status": .string("done"), "clips_total": .int(0), "clips_done": .int(0), "fallback_reason": .null,
                "next_attempt_at": .null, "summary_sent_at": now,
            ])
            try writeCoverage(day, camera, fallback: nil)
            Self.log.info("Ngày \(day) quán nghỉ: đã ghi vào events.jsonl")
            return
        }
        let attempts = (try c.state.dayJob(day, camera: camera.name)?["attempts"]?.looseInt ?? 0) + 1
        try c.state.updateDayJob(day, camera: camera.name, ["clips_status": .string("running"), "clips_done": .int(0)])
        let result = try await makeClips(day, camera)
        let status: String
        var next = JSONValue.null
        if ["clips_disabled", "ffmpeg_missing"].contains(result.fallback) {
            status = "fallback"  // thử lại cũng không khác
        } else if result.failed == 0 {
            status = "done"
        } else if attempts < Self.maxAttempts {
            status = "partial"
            next = later()
        } else {
            status = result.fallback == nil ? "done" : "fallback"
        }
        try c.state.updateDayJob(day, camera: camera.name, [
            "clips_status": .string(status), "clips_total": .int(result.total), "clips_done": .int(result.done),
            "fallback_reason": .opt(result.fallback), "attempts": .int(attempts), "next_attempt_at": next,
        ])
        try writeCoverage(day, camera, fallback: result.fallback)
        // Không gửi tin tổng kết nữa (005 §5) nhưng vẫn đánh dấu đã xử lý.
        if (try c.state.dayJob(day, camera: camera.name)?.text("summary_sent_at") ?? "").isEmpty {
            try c.state.updateDayJob(day, camera: camera.name, ["summary_sent_at": now])
            Self.log.info("Đã ghi tổng kết ngày \(day) (coverage) vào events.jsonl; không gửi tin tổng kết")
        }
        Self.log.info("Job buổi sáng \(day) \(camera.name): \(status), \(result.done)/\(result.total) clip, lỗi \(result.failed)")
    }

    private func makeClips(_ day: String, _ camera: Camera) async throws -> ClipResult {
        let total = clipWindows(day, camera).count
        if total == 0 { return ClipResult() }
        guard c.config.clips.enabled, let clips else { return ClipResult(total: total, fallback: "clips_disabled") }
        return try await clips(day, camera)
    }

    // MARK: cửa sổ clip (001 data-model.md §6)

    private func mine(_ day: String, _ camera: Camera) -> [Record] {
        c.events.records().filter { $0.text("camera") == camera.name && $0.text("date") == day }
    }

    func clipWindows(_ day: String, _ camera: Camera) -> [Span] {
        let rows = mine(day, camera), (open, close) = c.modes.bounds(day), clip = c.config.clips
        let persons = rows.filter { $0.text("type") == "event" && c.modes.isPerson($0["event_type"]?.looseInt ?? 0) }
        let times = persons.compactMap { $0.time("timestamp") }.filter { $0 >= open && $0 < close }.sorted()
        let covered = rows.filter { $0.text("type") == "video_clip" && $0.text("clip_status") == "ok" }.compactMap { r -> Span? in
            guard let a = r.time("clip_start"), let b = r.time("clip_end") else { return nil }
            return (a, b)
        }
        let pre = Double(clip.preSeconds), post = Double(clip.postSeconds)
        var merged: [Span] = []
        for t in times {
            let w: Span = (t - pre, t + post)
            if let last = merged.last, w.start.timeIntervalSince(last.end) < Double(clip.mergeGapSeconds) {
                merged[merged.count - 1].end = max(last.end, w.end)
            } else {
                merged.append(w)
            }
        }
        var out: [Span] = []
        for w in merged {
            for part in Self.subtract((max(w.start, open - pre), min(w.end, close + post)), covered) {
                var at = part.start
                while at < part.end {
                    let end = min(at + Double(clip.maxSeconds), part.end)
                    out.append((at, end))
                    at = end
                }
            }
        }
        return out
    }

    static func subtract(_ span: Span, _ covered: [Span]) -> [Span] {
        var parts = [span]
        for hole in covered.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            parts = parts.flatMap { p -> [Span] in
                if hole.end <= p.start || hole.start >= p.end { return [p] }
                return (p.start < hole.start ? [(p.start, hole.start)] : []) + (hole.end < p.end ? [(hole.end, p.end)] : [])
            }
        }
        return parts.filter { $0.end.timeIntervalSince($0.start) >= 1 }
    }

    // MARK: coverage

    func writeCoverage(_ day: String, _ camera: Camera, fallback: String?) throws {
        let (open, close) = c.modes.bounds(day), closed = c.modes.isClosed(day)
        let rows = mine(day, camera).filter { $0.text("window") == Modes.open }
        let events = rows.filter { $0.text("type") == "event" }
        let clips = rows.filter { $0.text("type") == "video_clip" }
        let good = clips.filter { $0.text("clip_status") == "ok" }
        let shots = rows.filter { $0.text("type") == "scheduled" && $0.text("image_status") == "ok" }.compactMap { $0.time("timestamp") }.sorted()

        var gaps: [(from: String, to: String, reason: String)] = []
        if !closed {  // quán nghỉ: không có ảnh là đúng, không phải thiếu dữ liệu
            let offline = offlineSpans(camera, open, close)
            gaps += offline.map { (ShopTime.iso($0.start), ShopTime.iso($0.end), "camera_offline") }
            let limit = 2 * Double(camera.door ? c.config.schedule.doorSnapshotSeconds : c.config.schedule.snapshotMinutes * 60)
            let marks = [open] + shots.filter { $0 >= open && $0 < close } + [close]
            for (a, b) in zip(marks, marks.dropFirst()) where b.timeIntervalSince(a) > limit {
                for p in Self.subtract((a, b), offline) where p.end.timeIntervalSince(p.start) > limit {
                    gaps.append((ShopTime.iso(p.start), ShopTime.iso(p.end), "mac_off_no_snapshots"))
                }
            }
            for r in clips where r.text("clip_status") != "ok" {
                gaps.append((r.text("clip_start") ?? "", r.text("clip_end") ?? "", "playback_unavailable"))
            }
            gaps.sort { $0.from < $1.from }
        }
        func seconds(_ r: Record) -> Double {
            switch r["duration_s"] { case let .double(d)?: return d; case let .int(i)?: return Double(i); default: return 0 }
        }
        var extra: Record = [
            "open_start": .string(Schedule.hhmm(c.config.schedule.openStart)), "open_end": .string(Schedule.hhmm(c.config.schedule.openEnd)),
            "events_count": .int(events.count),
            "person_events_count": .int(events.filter { c.modes.isPerson($0["event_type"]?.looseInt ?? 0) }.count),
            "clips_count": .int(good.count), "clips_total_s": .double((good.map(seconds).reduce(0, +) * 10).rounded() / 10),
            "scheduled_count": .int(shots.count),
            "gaps": .array(gaps.map { .object(["from": .string($0.from), "to": .string($0.to), "reason": .string($0.reason)]) }),
            "clip_fallback_reason": .opt(fallback),
        ]
        if closed {
            extra["store_closed"] = .bool(true)
            extra["note"] = .string("Ngày \(ShopTime.dmy(day: day)) quán đóng cửa, không thống kê khách.")
        }
        try c.events.append(.make(id: "coverage-\(day)-\(camera.name)", type: "coverage", camera: camera, when: open, window: Modes.open,
                                  abnormal: false, source: "daily_job", online: nil, extra))
        try c.state.updateDayJob(day, camera: camera.name, ["coverage_written": .int(1)])
    }

    private func offlineSpans(_ camera: Camera, _ open: Date, _ close: Date) -> [Span] {
        let changes = c.events.records().compactMap { r -> (Date, String)? in
            guard r.text("type") == "status", r.text("camera") == camera.name, let kind = r.text("status_kind"),
                  kind == "offline" || kind == "online", let at = r.time("timestamp") else { return nil }
            return (at, kind)
        }.sorted { $0 < $1 }
        var out: [Span] = [], down: Date?
        for (at, kind) in changes {
            if kind == "offline" { down = down ?? at } else if let start = down { out.append((start, at)); down = nil }
        }
        if let down { out.append((down, close)) }
        return out.filter { $0.end > open && $0.start < close }.map { (max($0.start, open), min($0.end, close)) }
    }
}
