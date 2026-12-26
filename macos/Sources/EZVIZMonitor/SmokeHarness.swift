import AppKit
import EZVIZMonitorCore
import Foundation

/// Smoke test cho bản .app đã đóng gói (005 §6). Chỉ chạy khi có biến môi trường `EZVIZ_SMOKE_DIR`
/// (do `macos/scripts/smoke_app.sh` đặt): dùng workspace và bộ UserDefaults riêng, chụp ảnh cửa sổ của chính app
/// (không cần quyền ghi màn hình), đóng rồi mở lại cửa sổ, Dừng, Thoát, đo độ trễ main thread và ghi `report.json`.
@MainActor
enum SmokeHarness {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static var isEnabled: Bool { env["EZVIZ_SMOKE_DIR"].map { !$0.isEmpty } ?? false }
    static var outDir: URL { URL(fileURLWithPath: env["EZVIZ_SMOKE_DIR"] ?? NSTemporaryDirectory()) }

    nonisolated static func makeDefaults() -> UserDefaults {
        let suite = "com.local.ezviz-monitor.smoke"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        let e = ProcessInfo.processInfo.environment
        if let w = e["EZVIZ_SMOKE_WORKSPACE"] { d.set(w, forKey: "workspacePath") }
        if let l = e["EZVIZ_SMOKE_LANGUAGE"] { d.set(l, forKey: "language") }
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
            // Thẻ camera dài ngắn khác nhau vẫn phải thẳng hàng.
            model.captureNotes["C6N"] = (false, "Dòng lỗi thử để thẻ C6N dài hơn thẻ H3C")
            try? await Task.sleep(for: .seconds(0.5))
            record("reopened", model)
            scrollContent(by: 160)
            try? await Task.sleep(for: .seconds(0.5))
            record("scrolled", model)
            // Ngày nghỉ (010): chỉ đổi trạng thái hiển thị, không gửi lệnh nào.
            scrollContent(by: -160)
            if var state = model.state {
                state.closedToday = true
                state.closedDays = [state.today.date, "2099-12-31", "2100-01-01", "2100-01-02"]
                model.state = state
            }
            try? await Task.sleep(for: .seconds(0.5))
            record("closed-day", model)
            // Bảng "Đặt lịch nghỉ" (011): mở, chụp, đóng; không gửi lệnh nào.
            model.planningClosedDays = true
            for _ in 0..<40 where mainWindow()?.attachedSheet == nil { try? await Task.sleep(for: .seconds(0.1)) }
            try? await Task.sleep(for: .seconds(0.5))
            let sheet = mainWindow()?.attachedSheet
            if let sheet { capture(sheet, "closed-days-sheet") }
            model.planningClosedDays = false
            for _ in 0..<40 where mainWindow()?.attachedSheet != nil { try? await Task.sleep(for: .seconds(0.1)) }
            steps.append(["name": "closed-days-sheet", "opened": sheet != nil, "sheet_left": mainWindow()?.attachedSheet != nil])
            await englishTour(model)
            await cleanupDialog(model)
            await model.stop()
            record("stopped", model)
            write(model)
            // Hộp thoại dọn dữ liệu đang mở cũng không được chặn thoát app.
            model.cleanupDialog.update(samplePrompt("quit")) { _, _ in }
            try? await Task.sleep(for: .seconds(1))
            // Thoát như Cmd+Q. Gọi qua run loop (không gọi thẳng trong Task trên main queue): applicationShouldTerminate
            // trả .terminateLater rồi chờ một Task khác trên main actor, gọi thẳng ở đây sẽ tự chặn chính nó.
            if env["EZVIZ_SMOKE_QUIT"] == "1" {
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        }
    }

    /// Đổi sang tiếng Anh khi app đang chạy rồi chụp từng màn hình và từng tab Settings.
    private static func englishTour(_ model: AppModel) async {
        let original = LanguageStore.shared.current
        steps.append(["name": "menu", "titles": NSApp.mainMenu?.items.map(\.title) ?? []])
        for text in ["C6N: đã chụp ảnh 06-00-00.jpg (chụp ngay)", "Bắt đầu giám sát 2 camera",
                     "H3C · 08:00–08:30: tạm hoãn tải video (camera đang offline), thử lại sau 10 phút"] {
            model.appendLocal(.info, "system", text)
        }
        model.setLanguage(.en)
        for section in SidebarItem.allCases {
            model.section = section
            try? await Task.sleep(for: .seconds(0.7))
            record("en-\(section.rawValue)", model)
        }
        AppDelegate.openSettingsWindow?()
        for _ in 0..<40 where model.settings == nil { try? await Task.sleep(for: .seconds(0.25)) }
        try? await Task.sleep(for: .seconds(1))
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.toolbar?.items.count ?? 0 >= 5 && $0 !== mainWindow() }),
           let items = window.toolbar?.items {
            for (i, item) in items.enumerated() {
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
                try? await Task.sleep(for: .seconds(0.7))
                capture(window, "en-settings-\(i)")
            }
            steps.append(["name": "settings", "tabs": items.map(\.label)])
            window.close()
        } else {
            steps.append(["name": "settings", "windows": NSApp.windows.map { "\($0.title) \($0.toolbar?.items.count ?? -1)" }])
        }
        model.section = .dashboard
        model.setLanguage(original)
        try? await Task.sleep(for: .seconds(0.5))
    }

    private static func samplePrompt(_ id: String) -> CleanupPrompt {
        CleanupPrompt(id: id, days: ["2026-12-19", "2026-12-20"], snapshots: 262, playback: 117, bytes: 2_581_900_000,
                      oldBefore: "2026-11-24", oldLines: 30, oldFiles: 5)
    }

    /// Hộp thoại dọn dữ liệu: đóng cửa sổ chính rồi gửi đề nghị, bấm từng nút và ghi câu trả lời. Không xoá gì.
    private static func cleanupDialog(_ model: AppModel) async {
        let original = LanguageStore.shared.current
        var answers: [String: Any] = [:]
        for (language, button) in [(AppLanguage.vi, 1), (.en, 0)] {
            model.setLanguage(language)
            if language == .vi { mainWindow()?.performClose(nil); try? await Task.sleep(for: .seconds(1)) }
            let name = "cleanup-\(language.rawValue)"
            model.cleanupDialog.update(samplePrompt(name)) { _, confirm in answers[name] = confirm }
            for _ in 0..<40 where mainWindow()?.attachedSheet == nil { try? await Task.sleep(for: .seconds(0.1)) }
            try? await Task.sleep(for: .seconds(0.7))
            guard let sheet = mainWindow()?.attachedSheet else { answers[name] = "không thấy hộp thoại"; continue }
            capture(sheet, name)
            func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
            let labels = button == 1 ? ["Huỷ", "Cancel"] : ["Xoá", "Delete"]
            let all = sheet.contentView.map(buttons) ?? []
            steps.append(["name": name, "buttons": all.map { "\($0.title)[\($0.keyEquivalent.debugDescription)]" }])
            all.first { labels.contains($0.title) }?.performClick(nil)
            try? await Task.sleep(for: .seconds(0.7))
        }
        model.setLanguage(original)
        steps.append(["name": "cleanup", "answers": answers, "sheet_left": mainWindow()?.attachedSheet != nil])
    }

    private static func capture(_ window: NSWindow, _ name: String) {
        // EZVIZ_SMOKE_REDRAW=1: màn hình đang khoá thì WindowServer trả ảnh trắng, vẽ lại nội dung thay thế.
        var rep = env["EZVIZ_SMOKE_REDRAW"] == "1" ? nil : composited(window).map { NSBitmapImageRep(cgImage: $0) }
        // Hộp thoại gắn vào cửa sổ (sheet) có thể không chụp riêng được: vẽ lại nội dung của nó.
        if rep == nil, let view = window.contentView?.superview ?? window.contentView {
            rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            if let rep {
                view.cacheDisplay(in: view.bounds, to: rep)
                // Nền của hộp thoại là vật liệu trong suốt, không có trong bản vẽ lại: tô nền phía sau cho đọc được chữ.
                if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSColor.windowBackgroundColor.setFill()
                        NSRect(origin: .zero, size: rep.size).fill(using: .destinationOver)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }
        if rep == nil { steps.append(["name": "\(name)-capture-failed", "number": window.windowNumber]) }
        try? rep?.representation(using: .png, properties: [:])?.write(to: outDir.appending(path: "\(name)-screen.png"))
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
    }

    /// Cuộn vùng nội dung lớn nhất, để thấy nội dung có chui dưới thanh tiêu đề không.
    private static func scrollContent(by dy: CGFloat) {
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        guard let root = mainWindow()?.contentView,
              let scroll = all(root).max(by: { $0.frame.width < $1.frame.width }) else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + dy))
        scroll.reflectScrolledClipView(clip)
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
                // Ảnh đúng như trên màn hình (cacheDisplay không vẽ nền thanh tiêu đề và hiệu ứng vật liệu).
                if let cg = composited(window),
                   let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appending(path: "\(name)-screen.png"))
                }
                step["distinct_colors_content"] = distinctColors(rep, skipTop: 60)
                step["window_visible"] = window.isVisible
            }
        } else {
            step["window_visible"] = false
        }
        steps.append(step)
    }

    /// Chụp cửa sổ của chính app sau khi WindowServer ghép hình. SDK mới ẩn hàm này nên gọi qua dlsym.
    private static func composited(_ window: NSWindow) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let includingWindow: UInt32 = 1 << 3, boundsIgnoreFraming: UInt32 = 1 << 0
        return unsafeBitCast(sym, to: Fn.self)(.null, includingWindow, UInt32(window.windowNumber),
                                               boundsIgnoreFraming)?.takeRetainedValue()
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
