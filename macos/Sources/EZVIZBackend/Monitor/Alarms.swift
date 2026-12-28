import Foundation

/// Nhận sự kiện camera: bắt kịp và hỏi định kỳ, khử trùng, lưu, phân loại bất thường, thử tải lại ảnh (001 R5).
final class Alarms {
    private static let log = Log("monitor.alarms")
    private static let lookback: TimeInterval = 10 * 60
    private static let cloudKeeps: TimeInterval = 7 * 86400
    private static let firstRun: TimeInterval = 86400
    private static let retryWindow: TimeInterval = 86400
    private static let notNeeded = "not_needed"  // sự kiện ngoài giờ không bất thường: không cần ảnh, không thử tải lại

    private let c: Context
    private let grouper: AbnormalGrouper
    init(_ context: Context, grouper: AbnormalGrouper) { c = context; self.grouper = grouper }

    static func label(_ type: Int?, _ name: String) -> String {
        switch type {
        case 10002: return "Phát hiện chuyển động"
        case 10013: return "Vượt đường kẻ"
        case 10014: return "Xâm nhập vùng"
        default: return name.isEmpty ? "Sự kiện \(type.map(String.init) ?? "None")" : name
        }
    }
    static func label(_ r: Record) -> String { label(r["event_type"]?.looseInt, r.text("event_name") ?? "") }

    private func cameras() throws -> [Camera] {
        try c.config.enabledCameras.filter { (try c.state.camera(serial: $0.serial)["missing_from_account"]?.looseInt ?? 0) == 0 }
    }

    /// `gap` khác nil khi lần lấy trước cũ hơn 7 ngày cloud còn giữ.
    private func fetchWindow(_ camera: Camera, _ now: Date) throws -> (start: Date, gap: Date?) {
        let cp = try c.state.checkpoint(camera.serial)
        let anchors = [cp.lastAlarmMS.flatMap { $0 == 0 ? nil : Date(timeIntervalSince1970: Double($0) / 1000) },
                       cp.lastPollAt.flatMap(ShopTime.parse)].compactMap { $0 }
        guard let newest = anchors.max() else { return (now.addingTimeInterval(-Self.firstRun), nil) }
        let anchor = newest.addingTimeInterval(-Self.lookback), oldest = now.addingTimeInterval(-Self.cloudKeeps)
        return anchor < oldest ? (oldest, anchor) : (anchor, nil)
    }

    private func ingest(_ camera: Camera, source: String) async throws -> [Record] {
        let now = c.clock.now()
        let start = try fetchWindow(camera, now).start
        let alarms = try await c.client.alarms(serial: camera.serial, fromMS: Int(start.timeIntervalSince1970 * 1000), toMS: c.clock.ms)
        let online = source == "catchup" ? nil : try c.state.camera(serial: camera.serial)["online"]?.looseInt.map { $0 != 0 }
        var new: [Record] = []
        for alarm in alarms { if let r = try await store(camera, alarm, source, online) { new.append(r) } }
        // Ghi cả khi không có sự kiện mới, để lượt sau biết lần lấy thành công gần nhất.
        try c.state.setLastPoll(camera.serial, at: ShopTime.iso(now))
        return new
    }

    /// Thứ tự an toàn khi bị dừng giữa chừng: ảnh → dòng JSON → đánh dấu đã thấy.
    private func store(_ camera: Camera, _ alarm: Alarm, _ source: String, _ online: Bool?) async throws -> Record? {
        let id = "ezviz-" + alarm.id
        if try c.state.isSeen(alarm.id) { return nil }
        if let existing = c.events.latest(id) {
            try c.state.recordSeen(alarmID: alarm.id, serial: camera.serial, timeMS: alarm.timeMS, recordID: id,
                                   imageStatus: existing.text("image_status") ?? "missing")
            return nil
        }
        let when = alarm.date, window = c.modes.window(when), abnormal = c.modes.isAbnormal(alarm.type, when)
        var image: String?, status: String, seen: String
        if window == Modes.afterHours, !abnormal {
            (status, seen) = ("missing", Self.notNeeded)
        } else if alarm.encrypted {
            (status, seen) = ("encrypted", "encrypted")
        } else if alarm.picURL.isEmpty {
            (status, seen) = ("missing", "missing")
        } else {
            do {
                image = try await c.media.download(alarm.picURL, kind: "snapshots", camera: camera.name, when: when)
                (status, seen) = ("ok", "ok")
            } catch let error as DownloadError {
                if Task.isCancelled { throw CancellationError() }  // đang thoát: để lần chạy sau lấy lại
                Self.log.warning("Không tải được ảnh sự kiện \(id): \(error)")
                (status, seen) = ("failed", "failed")
            }
        }
        let record = Record.make(id: id, type: "event", camera: camera, when: when, window: window, abnormal: abnormal, source: source,
                                 online: online, ["event_type": .int(alarm.type), "event_name": .string(alarm.name),
                                                  "image": .opt(image), "image_status": .string(status)])
        try c.events.append(record)
        try c.state.recordSeen(alarmID: alarm.id, serial: camera.serial, timeMS: alarm.timeMS, recordID: id, imageStatus: seen)
        return record
    }

    // MARK: bắt kịp

    private typealias Gap = (camera: String, from: Date, to: Date)

    /// Bắt kịp mọi camera; chỉ gửi một tin tổng hợp nếu có bất thường khác phát hiện người, hoặc có khoảng không lấy lại được.
    @discardableResult
    func catchUp() async throws -> [Record] {
        let now = c.clock.now()
        var since: [Date] = [], gaps: [Gap] = [], records: [Record] = []
        for camera in try cameras() {
            let (start, gap) = try fetchWindow(camera, now)
            if let last = try c.state.checkpoint(camera.serial).lastPollAt.flatMap(ShopTime.parse) { since.append(last) }
            if let gap {
                Self.log.warning("\(camera.name): sự kiện từ \(ShopTime.iso(gap)) đến \(ShopTime.iso(start)) đã quá 7 ngày, cloud không còn giữ")
                gaps.append((camera.name, gap, start))
            }
            do { records += try await ingest(camera, source: "catchup") } catch {
                if let e = error as? EzvizError, e.kind == .auth || e.kind == .rateLimit { throw e }
                if Task.isCancelled { throw CancellationError() }
                Self.log.warning("Bắt kịp \(camera.name) lỗi: \(error)")  // lượt hỏi sau thấy mốc cũ và bắt kịp lại
            }
        }
        let notable = records.filter { $0["abnormal"] == .bool(true) && !isDetection($0) }
        if !notable.isEmpty || !gaps.isEmpty {
            await c.dispatcher.send(summary(notable, gaps, since: since.min() ?? now.addingTimeInterval(-Self.firstRun), now: now))
        }
        return records
    }

    private func isDetection(_ r: Record) -> Bool { c.modes.isDetection(r["event_type"]?.looseInt, r.text("event_name") ?? "") }

    private func summary(_ records: [Record], _ gaps: [Gap], since: Date, now: Date) -> Notice {
        func at(_ d: Date) -> String { "\(ShopTime.hm(d)) \(ShopTime.dm(d))" }
        var lines: [String] = [], photos: [String] = []
        let sorted = records.sorted { ($0.text("timestamp") ?? "") < ($1.text("timestamp") ?? "") }
        var seen: [String] = []
        for r in sorted { if let name = r.text("camera"), !seen.contains(name) { seen.append(name) } }
        for camera in seen {
            let rows = sorted.filter { $0.text("camera") == camera }
            let times = rows.prefix(20).compactMap { $0.time("timestamp").map(ShopTime.hm) }.joined(separator: ", ")
            lines.append("• \(camera): \(rows.count) bất thường ngoài giờ (\(times)\(rows.count > 20 ? "…" : ""))")
            photos += rows.filter { $0.text("image_status") == "ok" }.compactMap { $0.text("image") }
        }
        for g in gaps { lines.append("⚠️ \(g.camera): không lấy lại được sự kiện \(at(g.from)) → \(at(g.to)) (cloud chỉ giữ 7 ngày)") }
        return Notice(title: "📥 Trong lúc Mac tắt (\(at(since)) → \(at(now))):", body: lines.joined(separator: "\n"),
                      photos: Array(photos.prefix(10)))
    }

    // MARK: hỏi định kỳ

    /// Lần lấy thành công gần nhất cũ hơn 2 chu kỳ (mất mạng lâu) thì chạy bắt kịp.
    func poll() async throws {
        let now = c.clock.now(), list = try cameras()
        for camera in list {
            let last = try c.state.checkpoint(camera.serial).lastPollAt
            if last.flatMap(ShopTime.parse).map({ now.timeIntervalSince($0) > Double(2 * c.config.schedule.alarmPollSeconds) }) ?? true {
                Self.log.info("Lần lấy sự kiện gần nhất đã cũ (\(last ?? "None")): chạy bắt kịp thay cho poll")
                try await catchUp()
                return
            }
        }
        for camera in list {
            for r in try await ingest(camera, source: "live") where r["abnormal"] == .bool(true) && !isDetection(r) {
                await grouper.add(r, Self.notice(r))
            }
        }
    }

    static func notice(_ r: Record) -> Notice {
        let when = r.time("timestamp") ?? Date()
        return Notice(title: "🚨 \(r.text("camera") ?? "") · \(label(r))",
                      body: "\(ShopTime.hms(when)) · \(ShopTime.dmy(day: ShopTime.day(when))) (ngoài giờ)",
                      photos: r.text("image_status") == "ok" ? [r.text("image")].compactMap { $0 } : [])
    }

    // MARK: thử tải lại ảnh trong 24 giờ

    func retryImages() async throws {
        let since = c.clock.now().addingTimeInterval(-Self.retryWindow)
        let rows = try c.state.retryCandidates(sinceMS: Int(since.timeIntervalSince1970 * 1000))
        for camera in c.config.enabledCameras {
            let items = rows.filter { $0.text("serial") == camera.serial }
            let times = items.compactMap { $0["alarm_time_ms"]?.looseInt }
            guard let first = times.min(), let last = times.max() else { continue }
            let fresh = try await c.client.alarms(serial: camera.serial, fromMS: first - 60_000, toMS: last + 60_000)
            for row in items {
                guard let alarm = fresh.last(where: { $0.id == row.text("alarm_id") }), !alarm.picURL.isEmpty,
                      var record = c.events.latest(row.text("record_id") ?? "") else { continue }
                if alarm.encrypted {
                    try c.state.setImageStatus(alarm.id, "encrypted")
                    record["image"] = .null
                    record["image_status"] = .string("encrypted")
                    try c.events.append(record)
                    continue
                }
                do {
                    record["image"] = .string(try await c.media.download(alarm.picURL, kind: "snapshots", camera: camera.name, when: alarm.date))
                } catch is DownloadError {
                    if Task.isCancelled { return }
                    try c.state.setImageStatus(alarm.id, "failed")
                    continue
                }
                record["image_status"] = .string("ok")
                try c.events.append(record)
                try c.state.setImageStatus(alarm.id, "ok")
            }
        }
    }
}
