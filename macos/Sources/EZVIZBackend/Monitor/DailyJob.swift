import Foundation

/// Kết quả cắt clip của một ngày.
struct ClipResult {
    var total = 0
    var done = 0
    var failed = 0
    var fallback: String?
}

/// Việc sau giờ đóng cửa: clip, bản ghi `coverage` của ngày (001 US7, 010, 012).
final class DailyJob {
    typealias Span = ClipPlan.Span
    private static let log = Log("monitor.daily")
    private static let clipLog = Log("monitor.clips")
    private static let maxAttempts = 3
    private static let retryAfter: TimeInterval = 30 * 60
    private static let lookbackDays = 7

    private let c: Context
    private let clips: ClipSource?
    /// Lượt cắt clip đang chạy ngoài vòng giám sát.
    private struct Running { let day: String, camera: Camera, attempts: Int, job: ClipJob; var result: ClipResult; var unavailable = 0 }
    private var running: Running?
    init(_ context: Context, clips: ClipSource? = nil) { c = context; self.clips = clips }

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

    func tick() throws {
        if running != nil { return try collect() }
        guard let door = c.config.doorCamera, let day = try dueDay(door) else { return }
        do { try run(day, door) } catch {
            Self.log.error("Job buổi sáng ngày \(day) lỗi: \(error)")
            try c.state.updateDayJob(day, camera: door.name, ["clips_status": .string("partial"), "next_attempt_at": later()])
        }
    }

    /// Đang thoát: huỷ clip đang cắt, vẫn ghi clip đã xong. Lần chạy sau `recover()` tính lượt này.
    func stop() async {
        guard let job = running?.job else { return }
        job.cancel()
        await job.wait()
        do { try record(job.take().made) } catch { Self.log.error("Không ghi được clip đã cắt: \(error)") }
        running = nil
    }

    func waitForClips() async { await running?.job.wait() }

    private func run(_ day: String, _ camera: Camera) throws {
        if c.modes.isClosed(day) {
            try c.state.updateDayJob(day, camera: camera.name, [
                "clips_status": .string("done"), "clips_total": .int(0), "clips_done": .int(0), "fallback_reason": .null,
                "next_attempt_at": .null, "summary_sent_at": .string(ShopTime.iso(c.clock.now())),
            ])
            try writeCoverage(day, camera, fallback: nil)
            Self.log.info("Ngày \(day) quán nghỉ: đã ghi vào events.jsonl")
            return
        }
        let attempts = (try c.state.dayJob(day, camera: camera.name)?["attempts"]?.looseInt ?? 0) + 1
        try c.state.updateDayJob(day, camera: camera.name, ["clips_status": .string("running"), "clips_done": .int(0)])
        let windows = clipWindows(day, camera)
        var result = ClipResult(total: windows.count)
        if windows.isEmpty { return try complete(day, camera, attempts, result) }
        guard c.config.clips.enabled, let clips, clips.available() else {
            result.fallback = c.config.clips.enabled ? "ffmpeg_missing" : "clips_disabled"
            return try complete(day, camera, attempts, result)
        }
        let items = try windows.map { ($0, path: "\(c.config.dataDir)/" + (try c.media.newName(kind: "clips", camera: camera.name, when: $0.start, type: "mp4"))) }
        let job = ClipJob(camera, items, concurrent: c.config.clips.maxConcurrent, record: clips.begin())
        running = Running(day: day, camera: camera, attempts: attempts, job: job, result: result)
    }

    private func collect() throws {
        guard let job = running?.job else { return }
        let (made, ended) = job.take()
        try record(made)
        guard let r = running else { return }
        if !ended {
            if !made.isEmpty { try c.state.updateDayJob(r.day, camera: r.camera.name, ["clips_done": .int(r.result.done), "clips_total": .int(job.total)]) }
            return
        }
        running = nil
        var result = r.result
        if result.done == 0, result.failed > 0, r.unavailable == result.failed { result.fallback = "playback_unavailable" }
        try complete(r.day, r.camera, r.attempts, result)
    }

    private func record(_ made: [ClipJob.Made]) throws {
        guard let camera = running?.camera else { return }
        for m in made {
            let w = m.window, name = String(m.path.dropFirst(c.config.dataDir.count + 1)), length = m.seconds ?? w.seconds
            try c.events.append(.make(
                id: Self.clipID(camera.name, w.start), type: "video_clip", camera: camera, when: w.start, window: Modes.open, abnormal: false,
                source: "daily_job", online: nil, [
                    "clip": m.seconds == nil ? .null : .string(name), "clip_start": .string(ShopTime.iso(w.start)), "clip_end": .string(ShopTime.iso(w.end)),
                    "duration_s": .double((max(length, 0.1) * 10).rounded() / 10), "alarm_ids": .strings(w.alarmIDs),
                    "clip_status": .string(m.seconds == nil ? "failed" : "ok"),
                ]))
            if m.seconds == nil {
                running?.result.failed += 1
                if m.unavailable { running?.unavailable += 1 }
                Self.clipLog.warning("Clip \(camera.name) \(PlaybackDownloader.range((w.start, w.end))) lỗi: \(m.error)")
            } else {
                running?.result.done += 1
                Self.clipLog.info("Clip \(camera.name) \(name) (\(Int(length.rounded()))s, \(w.alarmIDs.count) lượt người)")
            }
        }
    }

    static func clipID(_ camera: String, _ start: Date) -> String {
        "clip-\(camera)-" + ShopTime.naive(start).replacingOccurrences(of: "T", with: "-").replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: #"^(\d{4})-(\d{2})-(\d{2})"#, with: "$1$2$3", options: .regularExpression)
    }

    private func complete(_ day: String, _ camera: Camera, _ attempts: Int, _ result: ClipResult) throws {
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
            try c.state.updateDayJob(day, camera: camera.name, ["summary_sent_at": .string(ShopTime.iso(c.clock.now()))])
            Self.log.info("Đã ghi tổng kết ngày \(day) (coverage) vào events.jsonl; không gửi tin tổng kết")
        }
        Self.log.info("Job buổi sáng \(day) \(camera.name): \(status), \(result.done)/\(result.total) clip, lỗi \(result.failed)")
    }

    private func mine(_ day: String, _ camera: Camera) -> [Record] {
        c.events.records().filter { $0.text("camera") == camera.name && $0.text("date") == day }
    }

    func clipWindows(_ day: String, _ camera: Camera) -> [ClipWindow] {
        let rows = mine(day, camera), (open, close) = c.modes.bounds(day)
        let persons = rows.filter { $0.text("type") == "event" && c.modes.isPerson($0["event_type"]?.looseInt ?? 0) }.compactMap { r -> (at: Date, id: String)? in
            guard let at = r.time("timestamp"), let id = r.text("id") else { return nil }
            return (at, id.hasPrefix("ezviz-") ? String(id.dropFirst(6)) : id)
        }
        let covered = rows.filter { $0.text("type") == "video_clip" && $0.text("clip_status") == "ok" }.compactMap { r -> Span? in
            guard let a = r.time("clip_start"), let b = r.time("clip_end") else { return nil }
            return (a, b)
        }
        return ClipPlan.windows(persons, open: open, close: close, c.config.clips, covered: covered)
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
                for p in ClipPlan.subtract((a, b), offline) where p.end.timeIntervalSince(p.start) > limit {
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
