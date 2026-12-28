import Foundation

extension Schedule {
    /// Các khung 30 phút cố định trong giờ mở cửa, tính bằng phút trong ngày (005 §2).
    var playbackWindows: [(start: Int, end: Int)] { stride(from: openStart, to: openEnd, by: 30).map { ($0, min($0 + 30, openEnd)) } }
}

/// Tự tải video thẻ nhớ theo khung 30 phút: tải bù, hoãn khi lỗi tạm thời, chờ khi mất mạng, một tin cho mỗi lượt (005, 010).
/// Việc tải chạy trong Task riêng; `tick` chỉ đọc kết quả nên vòng giám sát không bao giờ phải chờ.
final class AutoPlayback: @unchecked Sendable {
    typealias Interval = PlaybackDownloader.Interval
    typealias Row = StateQuery.Row
    struct Result {
        var outcomes: [PlaybackDownloader.Outcome]
        var networkLost = false
    }
    /// Tải một khung vào thư mục; ném `PlaybackError` khi không tải được, `CancellationError` khi bị huỷ.
    typealias Runner = @Sendable (_ camera: Camera, _ start: Date, _ end: Date, _ folder: String,
                                  _ progress: @escaping @Sendable (Double, String) -> Void) async throws -> Result

    private static let log = Log("playback_auto")
    static let settle: TimeInterval = 8
    static let everySeconds: TimeInterval = 5
    private static let workers = 2
    private static let maxDeferrals = 6
    private static let deferDelay: TimeInterval = 10 * 60
    private static let networkDelay: TimeInterval = 60
    static let networkReason = "Mac mất mạng hoặc vừa ngủ, chờ có mạng lại"
    private static let keepDays = 8
    private static let liveLateness: TimeInterval = 15 * 60
    private static let finished: Set<String> = ["done", "partial", "failed", "cancelled", "expired"]
    /// Lỗi tạm thời: chưa tải được gì thì để lại sau, không tính là hết lượt.
    private static let transientHints = ["Mất kết nối", "Chờ luồng", "HTTP 5", "camera đang bận", "Không đủ chỗ trống", "mã 20007"]
    static func isTransient(_ reason: String) -> Bool { transientHints.contains { reason.contains($0) } }

    private struct Key: Hashable {
        let day: String, camera: String, start: String
        init(_ row: Row) { day = row.text("date") ?? ""; camera = row.text("camera") ?? ""; start = row.text("window_start") ?? "" }
    }
    private struct Job {
        let end: String, startedAt: String
        var task: Task<Void, Never>?
        var stopped = false
        var fraction = 0.0, message = ""
    }

    private let c: Context
    private let runner: Runner
    private let changed: (_ camera: String, _ day: String) -> Void
    private let lock = NSLock()
    private var jobs: [Key: Job] = [:]
    private var results: [(Key, Swift.Result<Result, Error>)] = []
    private var stopping = false
    private(set) var savedAt: [String: String] = [:]

    init(_ context: Context, runner: @escaping Runner, changed: @escaping (String, String) -> Void) {
        c = context
        self.runner = runner
        self.changed = changed
    }

    // MARK: vòng đời

    /// Khung đang tải dở của lần chạy trước quay về hàng đợi.
    func start() throws {
        let resumed = try c.state.playbackResetRunning()
        if resumed > 0 { Self.log.info("Tiếp tục \(resumed) khung video thẻ nhớ đang tải dở lần trước") }
        try c.state.playbackPurge(before: ShopTime.shift(c.clock.today, by: -Self.keepDays))
    }

    /// Huỷ mọi lượt tải, giữ file đã xong, đưa khung dở về hàng đợi. Không gửi tin.
    func stop() async {
        stopping = true
        cancelAll()
        await idle()
        do { _ = try c.state.playbackResetRunning() } catch { Self.log.warning("Dừng tải video thẻ nhớ lỗi: \(error)") }
        lock.withLock { jobs = [:] }
    }

    /// Chờ các lượt đang tải kết thúc.
    func idle() async { for job in lock.withLock({ Array(jobs.values) }) { await job.task?.value } }

    @discardableResult
    private func cancelAll() -> Int {
        lock.withLock {
            let running = jobs.filter { !$0.value.stopped }
            for (key, job) in running {
                job.task?.cancel()
                jobs[key]?.stopped = true
            }
            return running.count
        }
    }

    /// Mac thức dậy hoặc có mạng lại: thử ngay các khung đang chờ.
    func onWake() throws {
        for job in try c.state.playbackJobs(status: "pending") where job.text("next_attempt_at") != nil { try update(job, ["next_attempt_at": .null]) }
    }

    /// `folder` tương đối với thư mục dữ liệu.
    func isBusy(folder: String) -> Bool { lock.withLock { jobs.keys.contains { "playback/\($0.camera)/\($0.day)" == folder } } }
    func isDownloading(_ day: String) -> Bool { lock.withLock { jobs.keys.contains { $0.day == day } } }

    /// Lượt đang chạy của từng camera, cho Tổng quan.
    func live() -> [String: JSONValue] {
        lock.withLock {
            Dictionary(jobs.map { key, job in
                (key.camera, .object(["date": .string(key.day), "window": .string("\(key.start)–\(job.end)"),
                                      "progress": .double((job.fraction * 1000).rounded() / 1000), "message": .string(job.message),
                                      "started_at": .string(job.startedAt)]))
            }) { $1 }
        }
    }

    // MARK: tick

    func tick() async throws {
        if stopping { return }
        let now = c.clock.now(), today = ShopTime.day(now)
        try drain(now)
        try expire(now)
        if c.modes.isClosed(today) {
            if cancelAll() > 0 { Self.log.info("Hôm nay quán nghỉ: dừng tự tải video thẻ nhớ") }
            try c.state.playbackDropPending(today)
        } else {
            try reconcile(now)
            try dispatch(now)
        }
        try await closeBatches(now)
    }

    private func update(_ row: Row, _ fields: Row) throws { try update(Key(row), fields) }
    private func update(_ key: Key, _ fields: Row) throws { try c.state.updatePlaybackJob(key.day, camera: key.camera, start: key.start, fields) }

    /// Ngày đã tới lượt dọn thì không tải nữa.
    private func expire(_ now: Date) throws {
        let last = ShopTime.shift(ShopTime.day(now), by: -c.config.mediaRetentionDays)
        for job in try c.state.playbackJobs(status: "pending") where (job.text("date") ?? "") <= last {
            try update(job, ["status": .string("expired"), "finished_at": .string(ShopTime.iso(now)),
                             "message": .string("quá hạn giữ video, không tải nữa")])
        }
    }

    /// Xếp hàng các khung đã qua của hôm nay mà chưa có trong state DB.
    private func reconcile(_ now: Date) throws {
        let cameras = c.config.autoPlaybackCameras, day = ShopTime.day(now)
        guard !cameras.isEmpty else { return }
        let known = Set(try c.state.playbackJobs(day: day).map(Key.init))
        let ready = c.config.schedule.playbackWindows.filter { ShopTime.at(day, minutes: $0.end) + Self.settle <= now }
        let new = ready.flatMap { w in cameras.map { ["date": .string(day), "camera": .string($0.name), "window_start": .string(Schedule.hhmm(w.start)),
                                                      "window_end": .string(Schedule.hhmm(w.end))] as Row } }.filter { !known.contains(Key($0)) }
        let starts = Set(new.compactMap { $0.text("window_start") }).sorted(), ends = new.compactMap { $0.text("window_end") }.sorted()
        guard let first = starts.first, let last = ends.last, let lastEnd = ShopTime.make("\(day)T\(last):00") else { return }
        let catchUp = starts.count > 1 || now.timeIntervalSince(lastEnd) > Self.liveLateness
        func digits(_ text: String) -> String { text.filter(\.isNumber) }
        let added = try c.state.addPlaybackBatch("\(day)_\(digits(first))-\(digits(last))_\(digits(ShopTime.hms(now)))", day: day,
                                                 kind: catchUp ? "catchup" : "live", at: ShopTime.iso(now), new)
        guard added > 0 else { return }
        Self.log.info(catchUp ? "Tải bù video thẻ nhớ \(first)–\(last): \(added) khung" : "Bắt đầu tải video thẻ nhớ \(first)–\(last)")
    }

    private func dispatch(_ now: Date) throws {
        let selected = c.config.autoPlaybackCameras
        for job in try c.state.playbackJobs(status: "pending") {
            let key = Key(job)
            let (count, busy) = lock.withLock { (jobs.count, jobs.keys.contains { $0.camera == key.camera }) }
            if count >= Self.workers { return }
            if busy || job.time("next_attempt_at").map({ $0 > now }) ?? false { continue }
            guard let camera = selected.first(where: { $0.name == key.camera }) else {
                try update(key, ["status": .string("cancelled"), "finished_at": .string(ShopTime.iso(now)),
                                 "message": .string("camera đã tắt tự tải video")])
                continue
            }
            if let hold = try hold(camera) { try postpone(job, now, hold) } else { try submit(job, camera, now) }
        }
    }

    private func hold(_ camera: Camera) throws -> String? {
        if try c.state.camera(serial: camera.serial)["online"]?.looseInt == 0 { return "camera đang offline" }
        let free = c.freeGB() ?? 0
        return free < c.config.minFreeGB + 1 ? "ổ đĩa chỉ còn \(Text.gb(free)) GB, chưa đủ chỗ để tải video" : nil
    }

    private func window(_ job: Row) -> Interval {
        func at(_ key: String) -> Date { ShopTime.make("\(job.text("date") ?? "")T\(job.text(key) ?? ""):00") ?? .distantPast }
        return (at("window_start"), at("window_end"))
    }
    private func name(_ job: Row) -> String { "\(job.text("camera") ?? "") · \(job.text("window_start") ?? "")–\(job.text("window_end") ?? "")" }
    private func count(_ job: Row, _ key: String) -> Int { job[key]?.looseInt ?? 0 }

    private static func json(_ spans: [Interval]) -> JSONValue {
        .string(JSONLine.encode(.array(spans.map { .strings([ShopTime.iso($0.start), ShopTime.iso($0.end)]) })))
    }

    /// Không tải được gì trong cả khung.
    private func fail(_ job: Row, _ now: Date, _ reason: String, _ more: Row = [:]) throws {
        let whole = window(job)
        let fields: Row = ["status": .string("failed"), "finished_at": .string(ShopTime.iso(now)), "message": .string(reason),
                           "missing": Self.json([whole]), "segments_ok": .int(0),
                           "segments_total": .int(max(1, Int((whole.end.timeIntervalSince(whole.start) / PlaybackDownloader.chunk).rounded(.up))))]
        try update(job, fields.merging(more) { $1 })
    }

    private func postpone(_ job: Row, _ now: Date, _ reason: String) throws {
        let times = count(job, "deferrals") + 1
        if times > Self.maxDeferrals {
            try fail(job, now, reason, ["deferrals": .int(times)])
            Self.log.warning("\(name(job)): không tải được video (\(reason))")
            return
        }
        if job.text("message") != reason {
            Self.log.info("\(name(job)): tạm hoãn tải video (\(reason)), thử lại sau \(Int(Self.deferDelay) / 60) phút")
        }
        try update(job, ["status": .string("pending"), "deferrals": .int(times), "message": .string(reason),
                         "next_attempt_at": .string(ShopTime.iso(now + Self.deferDelay))])
    }

    /// Mac mất mạng: về hàng đợi mà không tính lần hoãn; phần đã lưu được cộng dồn.
    private func waitForNetwork(_ job: Row, _ now: Date, new: Int = 0) throws {
        if job.text("message") != Self.networkReason { Self.log.info("\(name(job)): \(Self.networkReason) rồi tải tiếp (không tính lần thử)") }
        try update(job, ["status": .string("pending"), "next_attempt_at": .string(ShopTime.iso(now + Self.networkDelay)),
                         "message": .string(Self.networkReason), "new_files": .int(count(job, "new_files") + new)])
    }

    private func submit(_ job: Row, _ camera: Camera, _ now: Date) throws {
        let key = Key(job), whole = window(job)
        // Không bao giờ xin video tương lai hay sau giờ đóng cửa.
        let end = min(whole.end, c.modes.bounds(key.day).end, now - Self.settle)
        guard end > whole.start else { return }
        try update(key, ["status": .string("running"), "attempts": .int(count(job, "attempts") + 1), "next_attempt_at": .null])
        let folder = "\(c.config.dataDir)/playback/\(camera.name)/\(key.day)", runner = runner
        lock.withLock {
            jobs[key] = Job(end: job.text("window_end") ?? "", startedAt: ShopTime.iso(now))
            jobs[key]?.task = Task.detached { [weak self] in
                let result: Swift.Result<Result, Error>
                do {
                    let got = try await runner(camera, whole.start, end, folder) { [weak self] in self?.note(key, $0, $1) }
                    try Task.checkCancellation()
                    result = .success(got)
                } catch { result = .failure(Task.isCancelled ? CancellationError() : error) }
                self?.lock.withLock { self?.results.append((key, result)) }
            }
        }
    }

    private func note(_ key: Key, _ fraction: Double, _ message: String) {
        lock.withLock {
            jobs[key]?.fraction = max(0, min(1, fraction))
            jobs[key]?.message = Redactor.redact(message)
        }
    }

    private func drain(_ now: Date) throws {
        while let (key, result) = lock.withLock({ results.isEmpty ? nil : results.removeFirst() }) {
            lock.withLock { _ = jobs.removeValue(forKey: key) }
            guard let job = try c.state.playbackJobs(day: key.day, camera: key.camera, start: key.start).first else { continue }
            switch result {
            case let .success(got): try finish(job, now, got)
            case .failure(is CancellationError): try update(key, ["status": .string("pending")])
            case let .failure(error):
                let known = error as? PlaybackError
                // Lỗi lạ có thể chứa địa chỉ có chữ ký: chỉ giữ phần đã che.
                let text = known?.description ?? "\(type(of: error)): \(Redactor.redact("\(error)").prefix(160))"
                if known?.networkLost == true { try waitForNetwork(job, now) } else if Self.isTransient(text) { try postpone(job, now, text) } else {
                    try fail(job, now, text)
                    Self.log.warning("\(name(job)): không tải được video — \(text)")
                }
            }
        }
    }

    private func finish(_ job: Row, _ now: Date, _ got: Result) throws {
        let total = got.outcomes.count, ok = got.outcomes.filter(\.ok).count, new = got.outcomes.filter(\.new).count
        let missing = Self.merge(got.outcomes.flatMap(\.missing)), reason = got.outcomes.first { !$0.reason.isEmpty }?.reason ?? ""
        let nothing = ok == 0 && new == 0
        if !missing.isEmpty {
            if got.networkLost {
                try waitForNetwork(job, now, new: new)
                return noteSaved(job, now, new)
            }
            if nothing, Self.isTransient(reason), count(job, "deferrals") < Self.maxDeferrals { return try postpone(job, now, reason) }
        }
        try update(job, [
            "status": .string(missing.isEmpty ? "done" : nothing ? "failed" : "partial"), "finished_at": .string(ShopTime.iso(now)),
            "segments_total": .int(total), "segments_ok": .int(ok), "new_files": .int(count(job, "new_files") + new),
            "message": reason.isEmpty ? .null : .string(reason), "missing": Self.json(missing),
        ])
        if !missing.isEmpty {
            let why = reason.isEmpty ? "không rõ lý do" : reason
            Self.log.warning("\(name(job)): còn thiếu \(Self.text(missing, limit: 8)) (\(ok)/\(total) đoạn) — \(why)")
        } else if new > 0 {
            Self.log.info("\(name(job)): đủ \(ok)/\(total) đoạn video, lưu mới \(new) file")
        } else {
            Self.log.info("\(name(job)): đủ \(ok)/\(total) đoạn video (đã có sẵn)")
        }
        noteSaved(job, now, new)
    }

    private func noteSaved(_ job: Row, _ now: Date, _ new: Int) {
        guard new > 0, let camera = job.text("camera"), let day = job.text("date") else { return }
        savedAt[camera] = ShopTime.iso(now)
        changed(camera, day)
    }

    static func merge(_ spans: [Interval]) -> [Interval] {
        var out: [Interval] = []
        for s in spans.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if let last = out.last, s.start <= last.end { out[out.count - 1].end = max(last.end, s.end) } else { out.append(s) }
        }
        return out
    }

    static func text(_ spans: [Interval], limit: Int = 3) -> String {
        let parts = merge(spans).map { "\(ShopTime.clock($0.start))–\(ShopTime.clock($0.end))" }
        return parts.prefix(limit).joined(separator: ", ") + (parts.count > limit ? "…" : "")
    }

    static func missing(_ job: Row) -> [Interval] {
        let pairs = (try? JSONValue.parse(Data((job.text("missing") ?? "[]").utf8)))?.array ?? []
        return pairs.compactMap { p in
            guard let p = p.array, p.count == 2, let a = p[0].string.flatMap(ShopTime.parse), let b = p[1].string.flatMap(ShopTime.parse) else { return nil }
            return (a, b)
        }
    }

    // MARK: một tin cho mỗi lượt

    private func closeBatches(_ now: Date) async throws {
        for batch in try c.state.openPlaybackBatches() {
            let id = batch.text("id") ?? "", jobs = try c.state.playbackJobs(batch: id)
            guard jobs.allSatisfy({ Self.finished.contains($0.text("status") ?? "") }) else { continue }
            let notice = Self.notice(c.config, jobs, catchUp: batch.text("kind") == "catchup")
            if try c.state.closePlaybackBatch(id, status: notice == nil ? "silent" : "notified", at: ShopTime.iso(now)), let notice {
                await c.dispatcher.send(notice)
            }
        }
    }

    /// nil nếu lượt không lưu thêm gì và không thiếu gì, hoặc bị huỷ.
    static func notice(_ config: Config, _ jobs: [Row], catchUp: Bool) -> Notice? {
        let done = jobs.filter { ["done", "partial", "failed"].contains($0.text("status") ?? "") }
        func sum(_ rows: [Row], _ key: String) -> Int { rows.reduce(0) { $0 + ($1[key]?.looseInt ?? 0) } }
        let new = sum(done, "new_files"), incomplete = done.contains { !missing($0).isEmpty }
        guard new > 0 || incomplete, let from = done.compactMap({ $0.text("window_start") }).min(),
              let to = done.compactMap({ $0.text("window_end") }).max() else { return nil }
        let order = config.cameras.map(\.name)
        let names = Set(done.compactMap { $0.text("camera") }).sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        let cameras = names.map { name in (name, done.filter { $0.text("camera") == name }) }
        var saved = new > 0 ? "Lưu mới \(new) file vào data/playback." : "Không có file mới."
        if catchUp { saved += " Đã tải bù các khung bị lỡ khi Mac tắt hoặc app chưa chạy." }
        if !incomplete {
            let list = cameras.map { "\($0) \(sum($1, "segments_ok"))/\(sum($1, "segments_total"))" }.joined(separator: " · ")
            return Notice(title: "Đã tải xong video \(from)–\(to) · \(list)", body: saved)
        }
        let list = cameras.map { name, rows in
            let gaps = rows.flatMap(missing)
            return gaps.isEmpty ? "\(name) đủ" : "\(name) thiếu \(text(gaps))"
        }.joined(separator: " · ")
        let reason = done.first { !missing($0).isEmpty && !($0.text("message") ?? "").isEmpty }?.text("message")
        let title = new == 0 && sum(done, "segments_ok") == 0 ? "Không tải được video \(from)–\(to) · \(list)" : "Video \(from)–\(to) còn thiếu · \(list)"
        return Notice(title: title, body: saved + (reason.map { " Lý do: \($0)." } ?? "") + " Chi tiết trong Hoạt động; có thể tải lại tay ở mục Video thẻ nhớ.")
    }

    // MARK: tải thật

    /// Dùng đúng đường tải tay. Không có mạng thì khỏi mở luồng, khỏi dùng hết lượt thử lại.
    static func sdCard(client: EzvizClient, slots: StreamSlots, minFreeGB: Double) -> Runner {
        { camera, start, end, folder, progress in
            guard await client.http.reachable(client.apiBase) else { throw PlaybackError(networkReason, networkLost: true) }
            guard FFmpeg.available else { throw PlaybackError("Cần cài ffmpeg và ffprobe trên Mac (brew install ffmpeg).") }
            let session = PlaybackSession(client: client, slots: slots)
            try PlaybackDownloader.prepare(folder)
            // Đồng hồ hệ thống đứng yên khi Mac ngủ, giờ thật thì không.
            let wall = Date(), awake = ProcessInfo.processInfo.systemUptime
            let outcomes = try await PlaybackDownloader(session: session, camera: camera, folder: folder, minFreeGB: minFreeGB) { progress($2, $1) }
                .run(PlaybackDownloader.chunks(start, end))
            var result = Result(outcomes: outcomes)
            if outcomes.contains(where: { !$0.ok }) {
                let slept = Date().timeIntervalSince(wall) - (ProcessInfo.processInfo.systemUptime - awake) > 10
                if slept || session.offline { result.networkLost = true } else { result.networkLost = !(await client.http.reachable(client.apiBase)) }
            }
            return result
        }
    }
}
