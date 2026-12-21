import AppKit
import EZVIZMonitorCore
import Foundation

/// Smoke test cho bản .app đã đóng gói (005 §6). Chỉ chạy khi có biến môi trường `EZVIZ_SMOKE_DIR`
/// (do `macos/scripts/smoke_app.sh` đặt): dùng workspace và bộ UserDefaults riêng, chụp ảnh cửa sổ của chính app
/// (không cần quyền ghi màn hình), đóng rồi mở lại cửa sổ, Dừng, Thoát, đo độ trễ main thread và ghi `report.json`.
@MainActor
enum SmokeHarness {
    static let env = ProcessInfo.processInfo.environment
    static var isEnabled: Bool { env["EZVIZ_SMOKE_DIR"].map { !$0.isEmpty } ?? false }
    static var outDir: URL { URL(fileURLWithPath: env["EZVIZ_SMOKE_DIR"] ?? NSTemporaryDirectory()) }

    nonisolated static func makeDefaults() -> UserDefaults {
        let suite = "com.local.ezviz-monitor.smoke"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        let e = ProcessInfo.processInfo.environment
        if let w = e["EZVIZ_SMOKE_WORKSPACE"] { d.set(w, forKey: "workspacePath") }
        return d
    }

    private static var steps: [[String: Any]] = []
    private static var maxStall: TimeInterval = 0
    private static var lastBeat = Date()

    static func run(model: AppModel, delegate: AppDelegate) {
        guard isEnabled else { return }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                maxStall = max(maxStall, now.timeIntervalSince(lastBeat))
                lastBeat = now
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            record("before", model)
            lastBeat = Date(); maxStall = 0
            // Đóng cửa sổ: app vẫn chạy ở Dock; mở lại bằng đường của icon Dock.
            mainWindow()?.performClose(nil)
            try? await Task.sleep(for: .seconds(1))
            steps.append(["name": "closed", "visible_main_windows": NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.count,
                          "app_running": true])
            delegate.showMainWindow()
            try? await Task.sleep(for: .seconds(1.5))
            record("reopened", model)
            await model.stop()
            record("stopped", model)
            write(model)
            // Thoát như Cmd+Q. Gọi qua run loop (không gọi thẳng trong Task trên main queue): applicationShouldTerminate
            // trả .terminateLater rồi chờ một Task khác trên main actor, gọi thẳng ở đây sẽ tự chặn chính nó.
            if env["EZVIZ_SMOKE_QUIT"] == "1" {
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        }
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
    }

    private static func record(_ name: String, _ model: AppModel) {
        var step: [String: Any] = [
            "name": name,
            "monitor_status": model.status.title,
            "max_main_thread_stall_ms": Int(maxStall * 1000),
        ]
        if let window = mainWindow(), let frame = window.contentView?.superview {
            let rect = frame.bounds
            if let rep = frame.bitmapImageRepForCachingDisplay(in: rect) {
                frame.cacheDisplay(in: rect, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let url = outDir.appending(path: "\(name).png")
                    try? png.write(to: url)
                    step["image"] = url.lastPathComponent
                }
                step["distinct_colors_content"] = distinctColors(rep, skipTop: 60)
                step["window_visible"] = window.isVisible
            }
        } else {
            step["window_visible"] = false
        }
        steps.append(step)
    }

    /// Số màu khác nhau (lượng tử hoá) trên lưới 48×32 dưới toolbar. Rất ít màu = vùng nội dung trống trơn.
    private static func distinctColors(_ rep: NSBitmapImageRep, skipTop: Int) -> Int {
        var seen = Set<Int>()
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let top = min(h - 1, skipTop * h / max(1, Int(rep.size.height)))
        for gy in 0..<32 {
            for gx in 0..<48 {
                let x = gx * (w - 1) / 47, y = top + gy * (h - 1 - top) / 31
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(Int(c.redComponent * 15) << 8 | Int(c.greenComponent * 15) << 4 | Int(c.blueComponent * 15))
            }
        }
        return seen.count
    }

    private static func write(_ model: AppModel) {
        let report: [String: Any] = ["steps": steps,
                                     "activity": model.activity.map { "\($0.level.rawValue): \($0.message)" }]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outDir.appending(path: "report.json"))
        }
    }
}
