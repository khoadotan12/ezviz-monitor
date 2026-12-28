import Foundation

/// Camera online/offline, thẻ nhớ và ổ đĩa của Mac (001 FR-012–FR-014). Chỉ ghi và báo khi trạng thái đổi.
final class Health {
    private static let log = Log("monitor.health")
    private static let sdText: [Character: String] = ["1": "sai loại thẻ", "2": "chưa format", "3": "đang format"]
    private let c: Context
    private var diskAlertDay: String?
    init(_ context: Context) { c = context }

    private func record(_ camera: Camera, _ kind: String, _ detail: String, online: Bool?) throws {
        let now = c.clock.now(), window = c.modes.window(now)
        try c.events.append(.make(type: "status", camera: camera, when: now, window: window,
                                  abnormal: window == Modes.afterHours && ["offline", "sd_error", "no_sd"].contains(kind),
                                  source: "live", online: online, ["status_kind": .string(kind), "detail": .string(detail)]))
    }

    func checkOnline() async throws {
        let now = c.clock.now()
        let devices = Dictionary(try await c.client.devices().map { ($0.serial, $0) }, uniquingKeysWith: { $1 })
        for camera in c.config.enabledCameras {
            let row = try c.state.camera(serial: camera.serial)
            let missing = (row["missing_from_account"]?.looseInt ?? 0) != 0
            guard let device = devices[camera.serial] else {
                if !missing {
                    Self.log.warning("\(camera.name) không còn trong tài khoản EZVIZ; ngừng theo dõi")
                    try c.state.updateCamera(camera.serial, ["name": .string(camera.name), "missing_from_account": .int(1)])
                    try record(camera, "removed_from_account", "Camera không còn trong tài khoản EZVIZ", online: nil)
                    await c.dispatcher.send(Notice(
                        title: "❓ \(camera.name) không còn trong tài khoản EZVIZ",
                        body: "Đã ngừng theo dõi camera này. Chạy lại setup nếu bạn đã chuyển camera sang tài khoản khác."))
                }
                continue
            }
            var fields: Record = ["name": .string(camera.name), "online": .int(device.online ? 1 : 0),
                                  "encrypted": .int(device.encrypted ? 1 : 0), "model": device.model.isEmpty ? .null : .string(device.model)]
            if missing { fields["missing_from_account"] = .int(0) }
            if device.online { fields["last_online_at"] = .string(ShopTime.iso(now)) }
            try c.state.updateCamera(camera.serial, fields)
            guard let previous = row["online"]?.looseInt else {
                Self.log.info(device.online ? "\(camera.name) đang online" : "\(camera.name) đang offline")
                try record(camera, device.online ? "online" : "offline", "Trạng thái ban đầu", online: device.online)
                continue
            }
            if (previous != 0) == device.online { continue }
            let since = row.time("last_online_at")
            if device.online {
                Self.log.info("\(camera.name) online trở lại")
                let lost = since.map { " · mất kết nối \(Int((now.timeIntervalSince($0) / 60).rounded(.toNearestOrEven))) phút" } ?? ""
                try record(camera, "online", "Camera online trở lại", online: true)
                await c.dispatcher.send(Notice(title: "✅ \(camera.name) online trở lại (\(ShopTime.hm(now))\(lost))"))
            } else {
                Self.log.warning("\(camera.name) mất kết nối (offline). Kiểm tra nguồn điện và wifi của camera")
                let from = ShopTime.hm(since ?? now)
                try record(camera, "offline", "Camera offline từ \(from)", online: false)
                await c.dispatcher.send(Notice(title: "📴 \(camera.name) offline (từ \(from))"))
            }
        }
    }

    /// nil nếu camera không báo về thẻ nhớ.
    static func sdKind(_ num: Int, _ state: String) -> String? {
        if num < 0 { return nil }
        if num == 0 { return "no_sd" }
        return state.contains { $0 != "0" && $0 != "-" } ? "sd_error" : "sd_ok"
    }

    func checkSD() async throws {
        for camera in c.config.enabledCameras {
            let row = try c.state.camera(serial: camera.serial)
            if (row["missing_from_account"]?.looseInt ?? 0) != 0 || row["online"]?.looseInt == 0 { continue }
            let status: DeviceStatus
            do { status = try await c.client.status(serial: camera.serial, channel: camera.channel) } catch let error as EzvizError {
                if error.kind == .auth || error.kind == .rateLimit { throw error }
                Self.log.warning("\(camera.name): không đọc được trạng thái thẻ nhớ: \(error)")
                continue
            }
            guard let kind = Self.sdKind(status.diskNum, status.diskState) else { continue }
            let previous = row["disk_ok"]?.looseInt == nil ? nil
                : Self.sdKind(row["disk_num"]?.looseInt ?? 0, row["disk_state"]?.looseString ?? "")
            try c.state.updateCamera(camera.serial, [
                "name": .string(camera.name), "disk_num": .int(status.diskNum), "disk_state": .string(status.diskState),
                "disk_ok": .int(kind == "sd_ok" ? 1 : 0), "last_sd_check_at": .string(ShopTime.iso(c.clock.now())),
            ])
            if kind == previous || previous == nil && kind == "sd_ok" { continue }
            let detail: String, title: String
            switch kind {
            case "no_sd":
                detail = "Không thấy thẻ nhớ"
                title = "💾 \(camera.name): không có thẻ nhớ — camera không ghi hình vào thẻ"
            case "sd_error":
                let why = Set(status.diskState.filter { $0 != "0" && $0 != "-" }.map { Self.sdText[$0] ?? "mã \($0)" }).sorted().joined(separator: ", ")
                detail = "Thẻ nhớ lỗi (\(why))"
                title = "💾 \(camera.name): thẻ nhớ lỗi (\(why)) — camera có thể không ghi hình"
            default:
                detail = "Thẻ nhớ bình thường trở lại"
                title = "✅ \(camera.name): thẻ nhớ bình thường trở lại"
            }
            if kind == "sd_ok" { Self.log.info("\(camera.name): \(detail)") } else { Self.log.warning("\(camera.name): \(detail)") }
            try record(camera, kind, detail, online: true)
            await c.dispatcher.send(Notice(title: title))
        }
    }

    /// Tối đa một tin mỗi ngày.
    func checkDisk() async {
        guard let free = c.freeGB(), free < c.config.minFreeGB, diskAlertDay != c.clock.today else { return }
        diskAlertDay = c.clock.today
        Self.log.warning("Ổ đĩa chỉ còn \(Text.gb(free)) GB trống")
        await c.dispatcher.send(Notice(
            title: "💽 Ổ đĩa Mac chỉ còn \(Text.gb(free)) GB trống (< \(Text.short(c.config.minFreeGB)) GB)",
            body: "Tool tạm dừng lưu ảnh mới khi ổ đầy. Xoá bớt file hoặc giảm số ngày lưu dữ liệu."))
    }
}
