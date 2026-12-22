import AppKit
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
            // Thanh tiêu đề trong suốt: cắt ở mép trên để nội dung không cuộn chui dưới chữ.
            .clipped()
            .navigationTitle(section?.title ?? "EZVIZ Monitor")
        }
        // Không dùng toolbarBackground(.hidden): trên macOS 27 nó làm NavigationSplitView lặp bố cục, app crash khi mở.
        .background(PlainTitlebar())
    }
}

/// Bỏ nền và đường kẻ của thanh tiêu đề: cả hai thò sang trái 2pt qua vạch chia thanh bên.
private struct PlainTitlebar: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.titlebarSeparatorStyle = .none
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// "Đang mở cửa" hoặc "Ngoài giờ", tính theo giờ mở cửa trong cấu hình nên đúng cả khi giám sát chưa chạy.
struct OpeningBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            if let open = model.openingHours?.contains(ctx.date) ?? model.state?.isBusinessHours {
                Label(open ? "Đang mở cửa" : "Ngoài giờ", systemImage: open ? "storefront" : "moon.stars")
                    .foregroundStyle(open ? Color.green : Color.secondary)
            }
        }
    }
}

private struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            OpeningBadge().font(.caption)
            if let s = model.state {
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

    private func errorText(_ message: String) -> String {
        guard model.launchAgent?.running != true, let at = model.retryAt else { return message }
        return "\(message) App tự thử lại lúc \(TimeText.short(at))."
    }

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
                BannerRow(icon: "exclamationmark.triangle.fill", tint: .red, text: errorText(message)) {
                    Button("Mở log") { model.open(model.logDir) }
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
            Text("App sẽ dừng LaunchAgent com.local.ezviz-monitor, chuyển file plist vào thư mục sao lưu (không xoá) và gỡ app phụ cũ chỉ dùng để mở thư mục dữ liệu. config.toml, .env và dữ liệu không bị thay đổi. Sau đó app tự giám sát mỗi khi mở.")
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
            Text(text).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .help(text)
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
