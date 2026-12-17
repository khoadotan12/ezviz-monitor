import SwiftUI
import EZVIZMonitorCore

enum SidebarItem: String, CaseIterable, Identifiable {
    case dashboard, gallery, playback, activity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: return "Tổng quan"
        case .gallery: return "Thư viện ảnh"
        case .playback: return "Video thẻ nhớ"
        case .activity: return "Hoạt động"
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .gallery: return "photo.on.rectangle.angled"
        case .playback: return "sdcard"
        case .activity: return "list.bullet.rectangle"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var section: SidebarItem? = .dashboard

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(SidebarItem.allCases) { s in
                    NavigationLink(value: s) {
                        Label(s.title, systemImage: s.icon)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) { SidebarStatus().padding(12) }
        } detail: {
            VStack(spacing: 0) {
                Banners()
                if model.workspace == nil {
                    OnboardingView()
                } else {
                    switch section ?? .dashboard {
                    case .dashboard: DashboardView()
                    case .gallery: GalleryView()
                    case .playback: PlaybackView(job: model.playback)
                    case .activity: ActivityView()
                    }
                }
            }
            .navigationTitle(section?.title ?? "EZVIZ Monitor")
        }
        .toolbar { MonitorToolbar() }
    }
}

struct MonitorToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            AnalyzeTodayButton()
            StatusPill(status: model.status)
            if model.status.isActive || model.status == .stopping {
                Button { Task { await model.restart() } } label: {
                    Label("Khởi động lại", systemImage: "arrow.clockwise")
                }
                .help("Khởi động lại giám sát")
                .disabled(model.status != .running)
                Button { Task { await model.stop() } } label: {
                    Label("Dừng giám sát", systemImage: "stop.fill")
                }
                .help("Dừng giám sát")
                .disabled(model.status == .stopping)
            } else {
                Button { Task { await model.start() } } label: {
                    Label("Bắt đầu giám sát", systemImage: "play.fill")
                }
                .help("Bắt đầu giám sát")
                .disabled(model.workspace == nil)
            }
        }
    }
}

/// Nút "Phân tích hôm nay" (feature 004): gửi yêu cầu vào thread Codex, dùng được cả khi giám sát đang dừng.
struct AnalyzeTodayButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { Task { await model.analyzeToday() } } label: {
            HStack(spacing: 6) {
                if model.codexInFlight {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles")
                }
                Text(model.codexInFlight ? "Đang gửi…" : "Phân tích hôm nay")
            }
        }
        .tint(.purple)
        .foregroundStyle(.purple)
        .help("Gửi yêu cầu phân tích dữ liệu hôm nay đến Codex")
        .disabled(model.codexInFlight || model.workspace == nil)
        .accessibilityLabel("Phân tích hôm nay")
    }
}

struct StatusPill: View {
    let status: MonitorStatus

    var color: Color {
        switch status {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .stopped: return .secondary
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(status.title).font(.callout.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Trạng thái giám sát: \(status.title)")
    }
}

private struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let s = model.state {
                Label(s.isBusinessHours ? "Giờ mở cửa" : "Ngoài giờ",
                      systemImage: s.isBusinessHours ? "storefront" : "moon.stars")
                    .font(.caption)
                Text("\(s.openStart)–\(s.openEnd)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Thông báo lỗi chung, lỗi giám sát và đề nghị chuyển đổi LaunchAgent cũ (US2).
private struct Banners: View {
    @Environment(AppModel.self) private var model
    @State private var confirmMigrate = false

    var body: some View {
        VStack(spacing: 0) {
            if let la = model.launchAgent, la.needsMigration {
                BannerRow(icon: "arrow.triangle.2.circlepath", tint: .orange,
                          text: la.running
                              ? "LaunchAgent cũ (com.local.ezviz-monitor) đang chạy giám sát nền và sẽ tự chạy lại. Chuyển sang để app quản lý?"
                              : "Còn LaunchAgent cũ (com.local.ezviz-monitor) sẽ tự chạy khi đăng nhập. Chuyển sang để app quản lý?") {
                    Button("Chuyển đổi…") { confirmMigrate = true }
                }
            }
            if case let .error(message) = model.status {
                BannerRow(icon: "exclamationmark.triangle.fill", tint: .red, text: message) {
                    Button("Mở log") { model.open(model.logDir) }
                }
            }
            if let r = model.codexResult {
                BannerRow(icon: r.status == .queued ? "sparkles" : (r.ok ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill"),
                          tint: r.status == .queued ? .purple : (r.ok ? .orange : .red),
                          text: [r.message, r.detail].compactMap { $0 }.joined(separator: " · ")) {
                    if !r.ok && r.status == .blocked {
                        SettingsLink { Text("Mở Settings") }
                    }
                    Button("Đóng") { model.codexResult = nil }
                }
            }
            if let text = model.banner {
                BannerRow(icon: "info.circle.fill", tint: .blue, text: text) {
                    Button("Đóng") { model.banner = nil }
                }
            }
        }
        .confirmationDialog("Chuyển từ LaunchAgent cũ sang app?", isPresented: $confirmMigrate) {
            Button("Chuyển đổi") { Task { await model.migrateLaunchAgent() } }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("App sẽ dừng LaunchAgent com.local.ezviz-monitor, chuyển file plist vào thư mục sao lưu (không xoá) và gỡ app phụ cũ chỉ dùng để mở thư mục dữ liệu. config.toml, .env và dữ liệu không bị thay đổi. Sau đó giám sát chỉ chạy khi bạn bấm Bắt đầu.")
        }
    }
}

struct BannerRow<Actions: View>: View {
    let icon: String
    let tint: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(tint.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Chọn thư mục dự án", systemImage: "folder.badge.gearshape")
        } description: {
            Text("EZVIZ Monitor dùng lại cấu hình có sẵn: chọn thư mục có config.toml và .env (thư mục ezviz-monitor). Chưa có thì chạy lệnh setup theo docs/huong-dan-thiet-lap.md trước.")
        } actions: {
            Button("Chọn thư mục…") { model.chooseWorkspace() }
                .buttonStyle(.borderedProminent)
        }
    }
}
