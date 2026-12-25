import SwiftUI
import EZVIZMonitorCore

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    @State private var minLevel: ActivityLevel = .info
    @State private var category = ""

    private var rows: [ActivityEntry] {
        model.activity.reversed().filter { e in
            rank(e.level) >= rank(minLevel) && (category.isEmpty || e.category == category)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker(L("Mức độ", "Level"), selection: $minLevel) {
                    Text(L("Tất cả", "All")).tag(ActivityLevel.info)
                    Text(L("Cảnh báo trở lên", "Warnings and errors")).tag(ActivityLevel.warning)
                    Text(L("Chỉ lỗi", "Errors only")).tag(ActivityLevel.error)
                }
                .fixedSize()
                Picker(L("Nhóm", "Group"), selection: $category) {
                    Text(L("Tất cả", "All")).tag("")
                    ForEach(["lifecycle", "camera", "snapshot", "api", "alarm", "notify", "playback", "storage", "system"], id: \.self) {
                        Text(categoryName($0)).tag($0)
                    }
                }
                .fixedSize()
                Spacer()
                Button(L("Xoá danh sách", "Clear list")) { model.activity.removeAll() }
                Button { model.open(model.logDir) } label: { Label(L("Mở thư mục log", "Open log folder"), systemImage: "folder") }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(L("Chưa có hoạt động", "No activity yet"), systemImage: "list.bullet.rectangle",
                                       description: Text(L("Hoạt động của phiên giám sát sẽ hiện ở đây.", "Activity of this monitoring session appears here.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(rows) {
                    TableColumn(L("Giờ", "Time")) { e in
                        Text(TimeText.short(TimeText.parse(e.ts))).monospacedDigit()
                    }
                    .width(min: 70, ideal: 90, max: 120)
                    TableColumn(L("Mức", "Level")) { e in LevelLabel(level: e.level) }
                        .width(min: 70, ideal: 90, max: 110)
                    TableColumn(L("Nhóm", "Group")) { e in Text(categoryName(e.category)).foregroundStyle(.secondary) }
                        .width(min: 70, ideal: 100, max: 130)
                    TableColumn(L("Nội dung", "Message")) { e in Text(MessageText.show(e.message)).textSelection(.enabled).lineLimit(3) }
                }
            }
        }
    }

    private func rank(_ l: ActivityLevel) -> Int { l == .info ? 0 : l == .warning ? 1 : 2 }
}

func categoryName(_ c: String) -> String {
    switch c {
    case "lifecycle": return L("Giám sát", "Monitoring")
    case "camera": return "Camera"
    case "snapshot": return L("Chụp ảnh", "Capture")
    case "api": return "API"
    case "alarm": return L("Sự kiện", "Events")
    case "notify": return L("Thông báo", "Notifications")
    case "playback": return L("Video thẻ nhớ", "SD card video")
    case "storage": return L("Dọn dữ liệu", "Cleanup")
    default: return L("Hệ thống", "System")
    }
}

private struct LevelLabel: View {
    let level: ActivityLevel
    var body: some View {
        switch level {
        case .info: Label(L("Thông tin", "Info"), systemImage: "info.circle").foregroundStyle(.secondary)
        case .warning: Label(L("Cảnh báo", "Warning"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .error: Label(L("Lỗi", "Error"), systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }
}
