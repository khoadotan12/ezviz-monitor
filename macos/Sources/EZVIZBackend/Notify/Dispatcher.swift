import Foundation

struct Notice: Equatable {
    var title: String
    var body = ""
    var photos: [String] = []  // đường dẫn tương đối với thư mục dữ liệu
}

/// Thông báo macOS qua `osascript`; chữ đi qua tham số, không ghép vào script (100 R9).
enum MacNotifier {
    private static let log = Log("notify.macos")
    private static let script = "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run"

    static func show(_ title: String, _ body: String) {
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, title, body]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            log.warning("Không hiện được thông báo macOS: \(error.localizedDescription)")
            return
        }
        if done.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            log.warning("Không hiện được thông báo macOS: osascript không trả lời")
        }
    }
}

/// Gửi thông báo qua macOS và Telegram; Telegram lỗi thì xếp hàng thử lại trong 24 giờ (001 FR-016).
final class Dispatcher {
    private static let log = Log("notify.dispatcher")
    private static let backoff = [30, 60, 120, 300, 900]
    private static let keep: TimeInterval = 24 * 3600

    private let clock: Clock
    private let state: StateStore
    private let dataDir: String
    private let mac: ((String, String) -> Void)?
    private let telegram: Telegram?

    init(clock: Clock, state: StateStore, dataDir: String, mac: ((String, String) -> Void)?, telegram: Telegram?) {
        self.clock = clock
        self.state = state
        self.dataDir = dataDir
        self.mac = mac
        self.telegram = telegram
    }

    func send(_ notice: Notice) async {
        let firstLine = notice.body.split(separator: "\n").first.map(String.init) ?? ""
        mac?(String(notice.title.prefix(120)), String(firstLine.prefix(200)))
        guard telegram != nil else { return }
        let payload = JSONValue.object(["title": .string(notice.title), "body": .string(notice.body),
                                        "photos": .strings(Array(notice.photos.prefix(10))),
                                        "created_at": .string(ShopTime.iso(clock.now()))])
        do {
            try await deliver(payload)
            await reportExpired()
        } catch {
            Self.log.warning("Telegram chưa gửi được, đưa vào hàng đợi: \(error)")
            let kind = notice.photos.isEmpty ? "message" : notice.photos.count == 1 ? "photo" : "media_group"
            do { try state.outboxAdd(kind: kind, payload: payload, nextAttempt: later(Self.backoff[0])) } catch {
                Self.log.error("Không lưu được tin Telegram vào hàng đợi: \(error)")
            }
        }
    }

    private func later(_ seconds: Int) -> String { ShopTime.iso(clock.now().addingTimeInterval(Double(seconds))) }

    private func deliver(_ payload: JSONValue) async throws {
        let text = "\(payload["title"]?.string ?? "")\n\(payload["body"]?.string ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = (payload["photos"]?.array ?? []).compactMap(\.string).map { dataDir + "/" + $0 }
        try await telegram?.send(text, photos: photos.filter { FileManager.default.fileExists(atPath: $0) })
    }

    func flushOutbox() async throws {
        guard telegram != nil else { return }
        let now = clock.now()
        var delivered = false
        for row in try state.outbox(status: "pending", dueBy: ShopTime.iso(now)) {
            let created = row.payload["created_at"]?.string.flatMap(ShopTime.parse) ?? now
            if now.timeIntervalSince(created) >= Self.keep {
                try state.outboxUpdate(row.id, attempts: row.attempts, nextAttempt: ShopTime.iso(now), status: "expired")
                continue
            }
            do { try await deliver(row.payload) } catch {
                let attempts = row.attempts + 1, delay = Self.backoff[min(attempts, Self.backoff.count - 1)]
                try state.outboxUpdate(row.id, attempts: attempts, nextAttempt: later(delay), status: "pending")
                Self.log.info("Telegram vẫn lỗi (\(error)), thử lại sau \(delay) giây")
                break  // mạng hoặc Telegram đang lỗi: để các tin còn lại cho lượt sau
            }
            try state.outboxUpdate(row.id, attempts: row.attempts + 1, nextAttempt: ShopTime.iso(now), status: "sent")
            delivered = true
        }
        try state.outboxPurgeSent()
        if delivered { await reportExpired() }
    }

    /// Gộp các tin quá 24 giờ thành một tin khi Telegram gửi lại được.
    private func reportExpired() async {
        guard let expired = try? state.outbox(status: "expired"), !expired.isEmpty else { return }
        let times = expired.compactMap { $0.payload["created_at"]?.string.flatMap(ShopTime.parse) }.sorted()
        let span = times.isEmpty ? "" : "từ \(ShopTime.hm(times[0])) đến \(ShopTime.hm(times[times.count - 1])) (\(ShopTime.dm(times[times.count - 1]))) "
        do {
            try await telegram?.send("⚠️ \(expired.count) thông báo \(span)chưa gửi được qua Telegram\n"
                + "Đã hiện trên macOS; chi tiết trong data/events.jsonl")
            try state.outboxDelete(expired.map(\.id))
        } catch {}
    }

    /// Bỏ tin phát hiện người do bản trước 005 để lại trong hàng đợi.
    func purgeLegacyDetection() throws {
        let labels = ["Phát hiện chuyển động", "Vượt đường kẻ", "Xâm nhập vùng", "phát hiện người"]
        let ids = try state.outbox(status: "pending").filter { row in
            let title = row.payload["title"]?.string ?? ""
            return title.hasPrefix("☀️ Tổng kết") || title.hasPrefix("📥 Trong lúc Mac tắt")
                || title.hasPrefix("🚨") && labels.contains { title.contains($0) }
        }.map(\.id)
        guard !ids.isEmpty else { return }
        try state.outboxDelete(ids)
        Self.log.info("Bỏ \(ids.count) tin phát hiện người cũ còn chờ gửi Telegram (bản mới chỉ báo tải video)")
    }
}

/// Báo một tin khi gặp lỗi xác thực hoặc giới hạn lượt gọi, và một tin khi hết lỗi.
final class APIAlert {
    private let dispatcher: Dispatcher
    private var active = false
    init(_ dispatcher: Dispatcher) { self.dispatcher = dispatcher }

    func report(_ error: EzvizError?) async {
        if let error, !active {
            active = true
            await dispatcher.send(Notice(title: "⚠️ EZVIZ báo lỗi \(error.kind == .auth ? "xác thực" : "giới hạn lượt gọi")",
                                         body: "\(error). Tool tạm giãn chu kỳ gọi API tới 15 phút."))
        } else if error == nil, active {
            active = false
            await dispatcher.send(Notice(title: "✅ EZVIZ hoạt động lại bình thường"))
        }
    }
}

/// Theo từng camera: tin bất thường đầu tiên gửi ngay, các sự kiện sau trong `group` giây gộp thành một tin (001 FR-015).
final class AbnormalGrouper {
    private let dispatcher: Dispatcher
    private let clock: Clock
    private let group: TimeInterval
    private var open: [String: (until: Date, records: [Record])] = [:]

    init(_ dispatcher: Dispatcher, clock: Clock, seconds: Int) { self.dispatcher = dispatcher; self.clock = clock; group = Double(seconds) }

    func add(_ record: Record, _ notice: Notice) async {
        let now = clock.now(), camera = record.text("camera") ?? ""
        if let g = open[camera] {
            if now < g.until { open[camera]!.records.append(record); return }
            await send(camera, g.records)
        }
        await dispatcher.send(notice)
        open[camera] = (now.addingTimeInterval(group), [])
    }

    func flush() async {
        let now = clock.now()
        for (camera, g) in open.sorted(by: { $0.key < $1.key }) where now >= g.until {
            await send(camera, g.records)
            open[camera] = nil
        }
    }

    private func send(_ camera: String, _ unsorted: [Record]) async {
        let records = unsorted.sorted { ($0.text("timestamp") ?? "") < ($1.text("timestamp") ?? "") }
        guard let first = records.first?.time("timestamp"), let last = records.last?.time("timestamp") else { return }
        let minutes = max(1, Int((last.timeIntervalSince(first) / 60).rounded(.toNearestOrEven)))
        var counts: [(label: String, n: Int)] = []
        for r in records {
            let label = Alarms.label(r)
            if let i = counts.firstIndex(where: { $0.label == label }) { counts[i].n += 1 } else { counts.append((label, 1)) }
        }
        let body = counts.enumerated().sorted { ($1.element.n, $0.offset) < ($0.element.n, $1.offset) }
            .map { "\($0.element.label) ×\($0.element.n)" }.joined(separator: ", ")
        let photos = records.filter { $0.text("image_status") == "ok" }.compactMap { $0.text("image") }
        await dispatcher.send(Notice(
            title: "🚨 \(camera) · thêm \(records.count) sự kiện trong \(minutes) phút (\(ShopTime.hm(first))–\(ShopTime.hm(last)))",
            body: body, photos: Array(photos.prefix(10))))
    }
}
