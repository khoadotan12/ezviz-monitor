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
                Picker("Mức độ", selection: $minLevel) {
                    Text("Tất cả").tag(ActivityLevel.info)
                    Text("Cảnh báo trở lên").tag(ActivityLevel.warning)
                    Text("Chỉ lỗi").tag(ActivityLevel.error)
                }
                .fixedSize()
                Picker("Nhóm", selection: $category) {
                    Text("Tất cả").tag("")
                    ForEach(["lifecycle", "camera", "snapshot", "api", "alarm", "notify", "playback", "storage", "system"], id: \.self) {
                        Text(categoryName($0)).tag($0)
                    }
                }
                .fixedSize()
                Spacer()
                Button("Xoá danh sách") { model.activity.removeAll() }
                Button { model.open(model.logDir) } label: { Label("Mở thư mục log", systemImage: "folder") }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView("Chưa có hoạt động", systemImage: "list.bullet.rectangle",
                                       description: Text("Hoạt động của phiên giám sát sẽ hiện ở đây."))
            } else {
                Table(rows) {
                    TableColumn("Giờ") { e in
                        Text(TimeText.short(TimeText.parse(e.ts))).monospacedDigit()
                    }
                    .width(min: 70, ideal: 90, max: 120)
                    TableColumn("Mức") { e in LevelLabel(level: e.level) }
                        .width(min: 70, ideal: 90, max: 110)
                    TableColumn("Nhóm") { e in Text(categoryName(e.category)).foregroundStyle(.secondary) }
                        .width(min: 70, ideal: 100, max: 130)
                    TableColumn("Nội dung") { e in Text(e.message).textSelection(.enabled).lineLimit(3) }
                }
            }
        }
    }

    private func rank(_ l: ActivityLevel) -> Int { l == .info ? 0 : l == .warning ? 1 : 2 }
}

func categoryName(_ c: String) -> String {
    switch c {
    case "lifecycle": return "Giám sát"
    case "camera": return "Camera"
    case "snapshot": return "Chụp ảnh"
    case "api": return "API"
    case "alarm": return "Sự kiện"
    case "notify": return "Thông báo"
    case "playback": return "Video thẻ nhớ"
    case "storage": return "Dọn dữ liệu"
    default: return "Hệ thống"
    }
}

private struct LevelLabel: View {
    let level: ActivityLevel
    var body: some View {
        switch level {
        case .info: Label("Thông tin", systemImage: "info.circle").foregroundStyle(.secondary)
        case .warning: Label("Cảnh báo", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .error: Label("Lỗi", systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }
}
