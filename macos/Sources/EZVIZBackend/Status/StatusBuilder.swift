import Foundation

/// Số liệu cho Tổng quan và `status --json`, cùng nội dung với `status_info.py` (002 contracts/ipc.md). Chỉ đọc.
public struct StatusBuilder {
    let config: Config
    let state: StateQuery
    let now: Date
    let live: Live?
    private var today: String { ShopTime.day(now) }

    /// Phần chỉ tiến trình đang giám sát biết.
    public struct Live {
        var startedAt: Date?
        var nextCapture: (Camera) -> Date? = { _ in nil }
        var cleanupPrompt: JSONValue = .null
        var storageBytes: Int?
        /// Lượt tự tải đang chạy và giờ lưu video gần nhất, theo tên camera.
        var playback: [String: JSONValue] = [:]
        var savedAt: [String: String] = [:]
    }

    public init(config: Config, state: StateQuery, now: Date = Date(), live: Live? = nil) {
        self.config = config
        self.state = state
        self.now = now
        self.live = live
    }

    public func isOpen(closedToday: Bool) -> Bool {
        let minute = ShopTime.secondOfDay(now) / 60
        return !closedToday && minute >= config.schedule.openStart && minute < config.schedule.openEnd
    }

    /// Nội dung message `state`; không có `live` thì là số liệu lúc giám sát không chạy.
    public func snapshot() throws -> [String: JSONValue] {
        let data = DataFolder(config.dataDir)
        let closed = try state.closedDays(since: today)
        let closedToday = closed.contains(today)
        let nextRun = try nextPlaybackRun()
        let next = config.cameras.map { cam in live?.nextCapture(cam) }
        let cameras = try zip(config.cameras, next).map { cam, nextCapture -> JSONValue in
            let row = try state.camera(serial: cam.serial)
            var image = text(row["last_capture_image"])
            // Ảnh cũ có thể đã bị dọn: dùng ảnh mới nhất còn lại.
            if image.map({ !data.isFile($0) }) ?? true { image = data.latestSnapshot(camera: cam.name) }
            return .object([
                "name": .string(cam.name),
                "serial_tail": .string(String(cam.serial.suffix(4))),
                "model": .opt(text(row["model"])),
                "door": .bool(cam.door),
                "door_description": .string(cam.doorDescription),
                "enabled": .bool(cam.enabled),
                "online": flag(row["online"]),
                "missing_from_account": .bool((row["missing_from_account"]?.looseInt ?? 0) != 0),
                "snapshot_seconds": .int(cam.snapshotInterval(config.schedule)),
                "last_capture_at": .opt(text(row["last_capture_at"]) ?? DataFolder.captureTime(image)),
                "last_capture_image": .opt(image),
                "next_capture_at": .opt(nextCapture.map(ShopTime.iso)),
                "last_error": row["last_capture_error"] ?? .null,
                "sd": .string(Self.sdText(row)),
                "auto_playback": try playback(cam, nextRun: nextRun),
            ])
        }
        return [
            "ts": .string(ShopTime.iso(now)),
            "started_at": .opt(live?.startedAt.map(ShopTime.iso)),
            "mode": .string(isOpen(closedToday: closedToday) ? "business_hours" : "after_hours"),
            "closed_today": .bool(closedToday),
            "closed_days": .strings(closed),
            "open_start": .string(Schedule.hhmm(config.schedule.openStart)),
            "open_end": .string(Schedule.hhmm(config.schedule.openEnd)),
            "timezone": .string(ShopTime.zoneName),
            "last_sync_at": .opt(try state.latestPollAt().flatMap { ShopTime.parse($0) == nil ? nil : $0 }),
            "next_capture_at": .opt(next.compactMap { $0 }.min().map(ShopTime.iso)),
            "today": .object(data.todayCounts(today)),
            "media": .object(data.mediaCounts(today: today, retentionDays: config.mediaRetentionDays)),
            "cleanup_prompt": live?.cleanupPrompt ?? .null,
            "storage_bytes": .int(live?.storageBytes ?? data.storageBytes()),
            "data_dir": .string(config.dataDir),
            "cameras": .array(cameras),
            "clips": try clips(),
            "disk_free_gb": data.freeGB().map(JSONValue.double) ?? .null,
            "media_retention_days": .int(config.mediaRetentionDays),
        ]
    }

    /// Đầu ra của `status --json`: `state` cộng tình trạng tiến trình giám sát.
    public func status(monitoringPID: Int?, running: Bool) throws -> [String: JSONValue] {
        var out = try snapshot()
        let open = out["mode"] == .string("business_hours")
        out["running"] = .bool(running)
        out["pid"] = .opt(monitoringPID)
        out["monitoring_pid"] = .opt(monitoringPID)
        out["mode"] = .string(open ? "customer_count" : "after_hours")  // khác `state`, giữ như bản Python (R8)
        out["last_poll_at"] = .opt(try state.latestPollAt())
        out["telegram_pending"] = .int(try state.pendingTelegram())
        return out
    }

    private func text(_ value: JSONValue?) -> String? { value?.string.flatMap { $0.isEmpty ? nil : $0 } }
    private func flag(_ value: JSONValue?) -> JSONValue { value?.looseInt.map { .bool($0 != 0) } ?? .null }

    static func sdText(_ row: StateQuery.Row) -> String {
        guard row["disk_ok"]?.looseInt != nil else { return "chưa kiểm tra" }
        let num = row["disk_num"]?.looseInt ?? 0
        if num == 0 { return "không có thẻ" }
        let bad = Set((row["disk_state"]?.looseString ?? "").filter { $0 != "0" && $0 != "-" })
        if num < 0 || bad.isEmpty { return "bình thường" }
        let names: [Character: String] = ["1": "sai loại thẻ", "2": "chưa format", "3": "đang format"]
        return "lỗi: " + bad.map { names[$0] ?? String($0) }.sorted().joined(separator: ", ")
    }

    private func clips() throws -> JSONValue {
        guard let door = config.doorCamera, let j = try state.lastDayJob(camera: door.name) else { return .null }
        return .object([
            "date": j["date"] ?? .null, "camera": j["camera"] ?? .null, "status": j["clips_status"] ?? .null,
            "done": .int(j["clips_done"]?.looseInt ?? 0), "total": .int(j["clips_total"]?.looseInt ?? 0),
            "fallback_reason": j["fallback_reason"] ?? .null, "attempts": .int(j["attempts"]?.looseInt ?? 0),
            "summary_sent": .bool(text(j["summary_sent_at"]) != nil),
        ])
    }

    // MARK: tự tải video thẻ nhớ (005)

    static let settle = AutoPlayback.settle

    /// Giờ kết thúc các khung 30 phút trong ngày, tính bằng phút.
    var windowEnds: [Int] { config.schedule.playbackWindows.map(\.end) }

    private func nextPlaybackRun() throws -> String? {
        guard !config.autoPlaybackCameras.isEmpty else { return nil }
        let closed = Set(try state.closedDays(since: today))
        for ahead in 0..<368 {
            let day = ShopTime.shift(today, by: ahead)
            if closed.contains(day) { continue }
            for end in windowEnds {
                if let at = ShopTime.date(day: day, minutes: end)?.addingTimeInterval(Self.settle), at > now { return ShopTime.iso(at) }
            }
        }
        return nil
    }

    private func gaps(_ rows: [StateQuery.Row]) -> [String] {
        var spans: [(Date, Date)] = []
        for row in rows {
            guard let missing = row["missing"]?.string, let list = try? JSONValue.parse(Data(missing.utf8)).array else { continue }
            for pair in list {
                if let p = pair.array, p.count == 2, let a = p[0].string.flatMap(ShopTime.parse), let b = p[1].string.flatMap(ShopTime.parse) {
                    spans.append((a, b))
                }
            }
        }
        var merged: [(Date, Date)] = []
        for (a, b) in spans.sorted(by: { ($0.0, $0.1) < ($1.0, $1.1) }) {
            if let last = merged.last, a <= last.1 { merged[merged.count - 1].1 = max(last.1, b) } else { merged.append((a, b)) }
        }
        return merged.map { "\(ShopTime.clock($0.0))–\(ShopTime.clock($0.1))" }
    }

    private func playback(_ cam: Camera, nextRun: String?) throws -> JSONValue {
        let jobs = try state.playbackJobs(camera: cam.name, since: ShopTime.shift(today, by: -3))
        func status(_ r: StateQuery.Row) -> String { r["status"]?.string ?? "" }
        func str(_ r: StateQuery.Row, _ k: String) -> String { r[k]?.string ?? "" }
        let finished = jobs.filter { ["done", "partial", "failed"].contains(status($0)) && text($0["finished_at"]) != nil }
        let last = finished.max { a, b in
            (str(a, "finished_at"), str(a, "date"), str(a, "window_start")) < (str(b, "finished_at"), str(b, "date"), str(b, "window_start"))
        }
        let todays = jobs.filter { $0["date"]?.string == today }
        let queued = jobs.filter { ["pending", "running"].contains(status($0)) }
        let waiting = queued.first { text($0["next_attempt_at"]) != nil && text($0["message"]) != nil }
        let selected = config.autoPlaybackCameras.contains { $0.name == cam.name }
        return .object([
            "enabled": .bool(selected),
            "next_run_at": .opt(selected ? nextRun : nil),
            "current": live?.playback[cam.name] ?? .null,
            "queued": .int(queued.count),
            "waiting_reason": waiting?["message"] ?? .null,
            "today_done": .int(todays.filter { status($0) == "done" }.count),
            "today_windows": .int(windowEnds.count),
            "gaps_today": .strings(gaps(todays.filter { ["partial", "failed"].contains(status($0)) })),
            "last": last.map { l in
                .object([
                    "date": l["date"] ?? .null, "window": .string("\(str(l, "window_start"))–\(str(l, "window_end"))"),
                    "status": l["status"] ?? .null, "finished_at": l["finished_at"] ?? .null,
                    "segments_ok": l["segments_ok"] ?? .null, "segments_total": l["segments_total"] ?? .null,
                    "new_files": l["new_files"] ?? .null, "missing": .strings(gaps([l])), "message": l["message"] ?? .null,
                ])
            } ?? .null,
            "saved_at": .opt(live?.savedAt[cam.name]),
        ])
    }
}
