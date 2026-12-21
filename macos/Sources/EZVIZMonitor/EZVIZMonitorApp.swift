import AppKit
import SwiftUI

@main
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
        .commands {
            CommandGroup(after: .appInfo) {
                Divider()
                Button("Bắt đầu giám sát") { Task { await delegate.model.start() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(delegate.model.status.isActive)
            }
        }

        Settings {
            SettingsView()
                .environment(delegate.model)
        }
    }
}

/// Lưu hành động mở cửa sổ để bấm icon Dock mở lại cửa sổ chính đã đóng (FR-103).
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            AppDelegate.openMainWindow = { openWindow(id: "main") }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    static var openMainWindow: (() -> Void)?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        model.startPeriodicRefresh()
        Task {
            await model.reloadAll()
            await model.autoStartIfNeeded()
        }
        // Mac thức dậy trong giờ mở cửa: tự bắt đầu (nếu đợt mở cửa này chưa tự bắt đầu).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [model] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                await model.autoStartIfNeeded()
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

    func showMainWindow() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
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
