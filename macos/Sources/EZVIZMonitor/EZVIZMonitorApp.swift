import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        // Menu và hộp thoại chuẩn của macOS lấy ngôn ngữ lúc app khởi động. Đặt trong bộ nhớ, không ghi vào cài đặt.
        UserDefaults.standard.setVolatileDomain(
            UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                .merging(["AppleLanguages": [AppModel.storedLanguage.rawValue]]) { _, new in new },
            forName: UserDefaults.argumentDomain)
        EZVIZMonitorApp.main()
    }
}

struct EZVIZMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("EZVIZ Monitor", id: "main") {
            ContentView()
                .environment(delegate.model)
                .frame(minWidth: 900, minHeight: 600)
                .background(WindowOpener())
        }
        .defaultSize(width: 1180, height: 780)

        Settings {
            SettingsView()
                .environment(delegate.model)
        }
    }
}

/// Lưu hành động mở cửa sổ để bấm icon Dock mở lại cửa sổ chính đã đóng (FR-103).
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear.onAppear {
            AppDelegate.openMainWindow = { openWindow(id: "main") }
            AppDelegate.openSettingsWindow = { openSettings() }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    static var openMainWindow: (() -> Void)?
    static var openSettingsWindow: (() -> Void)?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        model.startPeriodicRefresh()
        Task {
            await model.reloadAll()
            await model.autoStartIfNeeded()
        }
        // Mac thức dậy: nếu giám sát chưa chạy (vd lỗi lúc ngủ) thì chạy lại ngay.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [model] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                await model.autoStartIfNeeded(afterWake: true)
            }
        }
        SmokeHarness.run(model: model, delegate: self)
    }

    /// Đóng cửa sổ chỉ ẩn app; giám sát tiếp tục, app vẫn ở Dock.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
    }

    func showMainWindow() {
        if let window = Self.mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            Self.openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Cmd+Q / Quit trên Dock: dừng backend êm rồi mới thoát, không để sót tiến trình (FR-103, FR-104).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateNow }
        quitting = true
        Task {
            await model.shutdownForQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
