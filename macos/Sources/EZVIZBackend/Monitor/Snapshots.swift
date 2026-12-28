import Foundation

/// Lượt chụp không thành công; câu lỗi đã nói rõ lý do và cách xử lý.
struct SnapshotError: Error, CustomStringConvertible { let description: String }

/// Ảnh định kỳ trong giờ mở cửa và Chụp ngay (001 US4, 002 FR-110/111, 005 §3).
///
/// Lượt bị lỡ không chụp bù. Chụp thành công, kể cả Chụp ngay, thì lượt sau = giờ chụp thật + chu kỳ của camera.
/// Chụp lỗi không đổi lịch. Khởi động lại thì dựng lịch từ `last_capture_at` trong state DB.
final class Snapshots {
    private static let log = Log("snapshot")
    static let tickSeconds: TimeInterval = 5
    static let minGap: TimeInterval = 4  // EZVIZ báo 20008 nếu chụp cùng camera quá nhanh

    private let c: Context
    private var nextDue: [String: Date] = [:]
    private var skipped: Set<String> = []  // camera đã có bản ghi `capture_skipped` trong đợt offline này

    init(_ context: Context) { c = context }

    private func interval(_ camera: Camera) -> TimeInterval { Double(camera.snapshotInterval(c.config.schedule)) }
    private func inHours(_ when: Date) -> Bool { c.modes.window(when) == Modes.open }

    private func due(_ camera: Camera) -> Date? {
        if let known = nextDue[camera.name] { return known }
        return (try? c.state.camera(serial: camera.serial))?.time("last_capture_at")?.addingTimeInterval(interval(camera))
    }

    /// Thời điểm sớm nhất từ `when` nằm trong giờ mở cửa, bỏ qua ngày nghỉ.
    private func nextOpening(_ when: Date) -> Date? {
        if inHours(when) { return when }
        for ahead in 0..<ClosedDays.maxAhead + 2 {
            let day = ShopTime.shift(ShopTime.day(when), by: ahead)
            let start = c.modes.bounds(day).start
            if when < start, !c.modes.isClosed(day) { return start }
        }
        return nil
    }

    func nextCapture(_ camera: Camera) -> Date? {
        guard camera.enabled, interval(camera) > 0 else { return nil }
        let now = c.clock.now()
        return nextOpening(max(due(camera) ?? now, now))
    }

    func tick() async throws {
        let now = c.clock.now()
        for camera in c.config.enabledCameras where interval(camera) > 0 && inHours(now) {
            if let due = due(camera), now < due { continue }
            nextDue[camera.name] = now.addingTimeInterval(interval(camera))
            if try c.state.camera(serial: camera.serial)["online"]?.looseInt == 0 {
                try skipOffline(camera, now)
                continue
            }
            skipped.remove(camera.name)
            do { _ = try await capture(camera, source: "live") } catch let error as SnapshotError {
                Self.log.warning("\(camera.name): bỏ lượt chụp định kỳ — \(error)")
            }
        }
    }

    /// Một bản ghi cho mỗi đợt offline, không thông báo.
    private func skipOffline(_ camera: Camera, _ now: Date) throws {
        try c.state.updateCamera(camera.serial, ["last_capture_error": .string("camera đang offline, sẽ chụp lại khi camera online")])
        guard skipped.insert(camera.name).inserted else { return }
        try c.events.append(.make(type: "status", camera: camera, when: now, window: c.modes.window(now), abnormal: false,
                                  source: "live", online: false, ["status_kind": .string("capture_skipped")]))
        Self.log.info("\(camera.name): offline, tạm bỏ ảnh định kỳ cho tới khi camera online")
    }

    private func fail(_ camera: Camera, _ message: String) throws -> SnapshotError {
        if Task.isCancelled { throw CancellationError() }
        try c.state.updateCamera(camera.serial, ["last_capture_error": .string(message)])
        return SnapshotError(description: message)
    }

    /// Chụp một ảnh và ghi một dòng `scheduled`. Lỗi xác thực và giới hạn lượt gọi được ném lại để giãn chu kỳ.
    @discardableResult
    func capture(_ camera: Camera, source: String) async throws -> Record {
        guard camera.enabled else {
            throw SnapshotError(description: "\(camera.name) đang tắt giám sát; bật lại trong Settings để chụp")
        }
        let row = try c.state.camera(serial: camera.serial)
        let online = row["online"]?.looseInt
        if online == 0 { throw try fail(camera, "camera đang offline, sẽ chụp lại khi camera online") }
        if let free = c.freeGB(), free < c.config.minFreeGB {
            throw try fail(camera, "ổ đĩa chỉ còn \(Text.gb(free)) GB (< \(Text.short(c.config.minFreeGB)) GB). "
                + "Giải phóng dung lượng hoặc giảm số ngày lưu trong Settings.")
        }
        let when = c.clock.now()
        if let last = row.time("last_capture_at"), when.timeIntervalSince(last) < Self.minGap {
            throw SnapshotError(description: "vừa chụp \(camera.name) xong, chờ vài giây rồi thử lại")
        }
        let url: String
        do { url = try await c.client.capture(serial: camera.serial, channel: camera.channel) } catch {
            if let e = error as? EzvizError, e.kind == .auth || e.kind == .rateLimit {
                try c.state.updateCamera(camera.serial, ["last_capture_error": .string("\(e)")])
                throw e
            }
            throw try fail(camera, "EZVIZ không chụp được ảnh: \(error)")
        }
        let image: String
        do { image = try await c.media.download(url, kind: "snapshots", camera: camera.name, when: when) } catch let error as DownloadError {
            throw try fail(camera, "tải ảnh lỗi: \(error). Sẽ thử lại ở lượt sau")
        } catch {
            throw try fail(camera, "không ghi được ảnh vào \(c.config.dataDir): \(error)")
        }
        let stem = ((image as NSString).lastPathComponent as NSString).deletingPathExtension
        let record = Record.make(id: "snap-\(camera.name)-\(stem)", type: "scheduled", camera: camera, when: when,
                                 window: c.modes.window(when), abnormal: false, source: source,
                                 online: (online ?? 0) != 0 ? true : nil, ["image": .string(image), "image_status": .string("ok")])
        try c.events.append(record)
        try c.state.updateCamera(camera.serial, ["last_capture_at": .string(ShopTime.iso(when)), "last_capture_image": .string(image),
                                                 "last_capture_error": .null])
        if interval(camera) > 0 { nextDue[camera.name] = when.addingTimeInterval(interval(camera)) }
        if source == "manual" {
            Self.log.info("\(camera.name): đã chụp ảnh \(image) (chụp ngay)")
        } else {
            Self.log.info("\(camera.name): đã chụp ảnh \(image)")
        }
        return record
    }
}
