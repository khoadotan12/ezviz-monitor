import Foundation

struct ClosedDaysError: Error, CustomStringConvertible { let description: String }

/// Ngày quán nghỉ (010): cả ngày tính là ngoài giờ, không chụp định kỳ, không tự tải video.
final class ClosedDays {
    private static let log = Log("closed_days")
    static let maxAhead = 366
    private static let readmeDays = 30
    private let state: StateStore
    private let clock: Clock
    init(state: StateStore, clock: Clock) { self.state = state; self.clock = clock }

    func isClosed(_ day: String) -> Bool { (try? state.isClosedDay(day)) ?? false }
    func forReadme() throws -> [String] { try state.closedDays(since: ShopTime.shift(clock.today, by: -Self.readmeDays)) }

    /// Đặt hoặc bỏ nghỉ; trả về những ngày thật sự đổi. Sai một ngày thì không đổi gì.
    func change(_ days: JSONValue?, closed: JSONValue?) throws -> [String] {
        let bad = ClosedDaysError(description: "Yêu cầu đổi ngày nghỉ không hợp lệ")
        guard let list = days?.array, !list.isEmpty, case let .bool(closed)? = closed else { throw bad }
        let today = clock.today, last = ShopTime.shift(today, by: Self.maxAhead)
        var wanted: Set<String> = []
        for item in list {
            guard let day = item.string, ShopTime.make(day + "T00:00:00") != nil else { throw bad }
            if day < today { throw ClosedDaysError(description: "Không đổi được ngày đã qua") }
            if day > last { throw ClosedDaysError(description: "Chỉ đặt được ngày nghỉ trong vòng một năm tới") }
            wanted.insert(day)
        }
        let current = Set(try state.closedDays(since: today))
        let changed = (closed ? wanted.subtracting(current) : wanted.intersection(current)).sorted()
        guard !changed.isEmpty else { return [] }
        try state.setClosedDays(changed, closed: closed, at: ShopTime.iso(clock.now()))
        let text = changed.map(ShopTime.dm(day:)).joined(separator: ", ")
        Self.log.info(closed ? "Đặt ngày nghỉ: \(text)" : "Bỏ ngày nghỉ: \(text)")
        return changed
    }
}

/// Phần tải video thẻ nhớ mà việc dọn cần biết. Bước 3 nối vào hàng đợi tự tải.
struct PlaybackLink {
    var isDownloading: (String) -> Bool = { _ in false }
    var busyFolder: (String) -> Bool = { _ in false }
    /// Danh sách video của camera trong ngày đã đổi: app làm mới màn Video thẻ nhớ.
    var changed: (_ camera: String, _ day: String) -> Void = { _, _ in }
}

/// Tới giờ đóng cửa của ngày nghỉ mà chưa mở cửa lại thì xoá, một lần, thứ app tự thu trước lúc đặt nghỉ (010, 012):
/// video thẻ nhớ và ảnh định kỳ. Giữ nguyên ảnh Chụp ngay, ảnh kèm sự kiện và clip.
final class ClosedMedia {
    private static let log = Log("closed_days")
    static let everySeconds: TimeInterval = 5
    private static let margin: TimeInterval = 60  // lượt tự tải bị dừng có thể kịp lưu nốt một đoạn

    private let c: Context
    private let playback: PlaybackLink
    private let cleared: (String) throws -> Void
    init(_ context: Context, playback: PlaybackLink, cleared: @escaping (String) throws -> Void) {
        c = context
        self.playback = playback
        self.cleared = cleared
    }

    func tick() throws {
        let now = c.clock.now()
        for (day, closedAt) in try c.state.closedDaysToClear(until: ShopTime.day(now)) {
            if now < c.modes.bounds(day).end || playback.isDownloading(day) { continue }
            guard let before = ShopTime.parse(closedAt)?.addingTimeInterval(Self.margin) else { continue }
            let media = MediaCleanup(dataDir: c.config.dataDir)
            let videos = media.scan(roots: ["playback"], savedBefore: before) { $0 == day }
            let deleted = media.delete(videos, quiet: true)
            let photos = try clearPhotos(day, before, media)
            try c.state.markClosedDayCleared(day)
            if deleted > 0 || photos > 0 {
                Self.log.info("Quán nghỉ ngày \(ShopTime.dm(day: day)): đã xoá \(deleted) video và \(photos) ảnh tự chụp")
            }
            for camera in Set(videos.files.map { String($0.split(separator: "/")[1]) }).sorted() { playback.changed(camera, day) }
            try cleared(day)
        }
    }

    private func clearPhotos(_ day: String, _ before: Date, _ media: MediaCleanup) throws -> Int {
        let taken = c.events.records().filter { r in
            r.text("type") == "scheduled" && r.text("source") == "live" && r.text("date") == day && r.text("image_status") == "ok"
                && !(r.text("image") ?? "").isEmpty && r.time("timestamp").map { $0 < before } ?? false
        }
        guard !taken.isEmpty else { return 0 }
        let names = Set(taken.compactMap { $0.text("image") })
        var found = media.scan(roots: ["snapshots"], savedBefore: before) { $0 == day }
        found.files = found.files.filter(names.contains)
        let deleted = media.delete(found, quiet: true)
        for var r in taken.sorted(by: { ($0.text("timestamp") ?? "") < ($1.text("timestamp") ?? "") })
        where !FileManager.default.fileExists(atPath: c.config.dataDir + "/" + (r.text("image") ?? "")) {
            r["image"] = .null
            r["image_status"] = .string("missing")
            try c.events.append(r)
        }
        return deleted
    }
}
