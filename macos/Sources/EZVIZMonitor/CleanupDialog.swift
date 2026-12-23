import AppKit
import EZVIZMonitorCore

/// Hộp thoại hỏi trước khi dọn dữ liệu cũ, gắn vào cửa sổ chính. Mỗi đề nghị chỉ hiện một lần.
@MainActor
final class CleanupDialog {
    private var shownID: String?
    private var alert: NSAlert?

    /// Gọi mỗi khi backend gửi trạng thái: có đề nghị mới thì hiện, đề nghị đã đổi hoặc hết hiệu lực thì đóng hộp thoại cũ.
    func update(_ prompt: CleanupPrompt?, answer: @escaping (CleanupPrompt, Bool) -> Void) {
        guard prompt?.id != shownID else { return }
        close()
        shownID = prompt?.id
        guard let prompt else { return }
        Task { await present(prompt, answer) }
    }

    /// Cho phép hỏi lại cùng đề nghị (câu trả lời chưa tới được backend).
    func forget() { shownID = nil }

    private func close() {
        guard let sheet = alert?.window else { return }
        alert = nil
        sheet.sheetParent?.endSheet(sheet, returnCode: .abort)
    }

    private func present(_ prompt: CleanupPrompt, _ answer: @escaping (CleanupPrompt, Bool) -> Void) async {
        guard let window = await mainWindow(), shownID == prompt.id else {
            if shownID == prompt.id { shownID = nil }  // chưa có cửa sổ: thử lại ở lần cập nhật sau
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        let delete = alert.addButton(withTitle: prompt.confirmLabel)
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""  // Return không được xoá nhầm; Esc = Huỷ
        alert.addButton(withTitle: prompt.cancelLabel).keyEquivalent = "\u{1b}"
        // Hộp thoại có thể mở qua đêm: vẫn cho Cmd+Q, đăng xuất và tắt máy.
        alert.window.preventsApplicationTerminationWhenModal = false
        self.alert = alert
        // Hiện lên trước nhưng không cướp bàn phím của app bạn đang gõ.
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        NSApp.requestUserAttention(.informationalRequest)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return }
            MainActor.assumeIsolated {
                self?.alert = nil
                answer(prompt, response == .alertFirstButtonReturn)
            }
        }
    }

    /// Cửa sổ chính; đang đóng thì mở lại rồi chờ tối đa 3 giây.
    private func mainWindow() async -> NSWindow? {
        if let w = AppDelegate.mainWindow, w.isVisible || w.isMiniaturized { return w }
        AppDelegate.openMainWindow?()
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            if let w = AppDelegate.mainWindow, w.isVisible { return w }
        }
        return nil
    }
}
