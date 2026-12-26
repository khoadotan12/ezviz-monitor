import AppKit
import SwiftUI
import EZVIZMonitorCore

enum SidebarItem: String, CaseIterable, Identifiable {
    case dashboard, gallery, playback, activity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: return L("Tổng quan", "Overview")
        case .gallery: return L("Thư viện ảnh", "Photo library")
        case .playback: return L("Video thẻ nhớ", "SD card video")
        case .activity: return L("Hoạt động", "Activity")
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

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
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
                    switch model.section ?? .dashboard {
                    case .dashboard: DashboardView()
                    case .gallery: GalleryView()
                    case .playback: PlaybackView(job: model.playback)
                    case .activity: ActivityView()
                    }
                }
            }
            // Màn nào không cao hết cửa sổ (không có dữ liệu) thì vẫn nằm sát trên, không bị canh giữa.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Thanh tiêu đề trong suốt: cắt ở mép trên để nội dung không cuộn chui dưới chữ.
            .clipped()
            .navigationTitle(model.section?.title ?? "EZVIZ Monitor")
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

/// "Hôm nay nghỉ", "Đang mở cửa" hoặc "Ngoài giờ", tính theo giờ mở cửa trong cấu hình nên đúng cả khi giám sát chưa chạy.
struct OpeningBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            if model.state?.isClosedToday == true {
                Label(L("Hôm nay nghỉ", "Closed today"), systemImage: "calendar.badge.minus").foregroundStyle(.orange)
            } else if let open = model.openingHours?.contains(ctx.date) ?? model.state?.isBusinessHours {
                Label(open ? L("Đang mở cửa", "Open now") : L("Ngoài giờ", "After hours"), systemImage: open ? "storefront" : "moon.stars")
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
        let shown = MessageText.show(message)
        guard model.launchAgent?.running != true, let at = model.retryAt else { return shown }
        let time = TimeText.short(at)
        return shown + " " + L("App tự thử lại lúc \(time).", "The app will retry at \(time).")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let la = model.launchAgent, la.needsMigration {
                BannerRow(icon: "arrow.triangle.2.circlepath", tint: .orange,
                          text: la.running
                              ? L("LaunchAgent cũ (com.local.ezviz-monitor) đang chạy giám sát nền và sẽ tự chạy lại. Chuyển sang để app quản lý?", "The old LaunchAgent (com.local.ezviz-monitor) is monitoring in the background and will restart by itself. Let the app take over?")
                              : L("Còn LaunchAgent cũ (com.local.ezviz-monitor) sẽ tự chạy khi đăng nhập. Chuyển sang để app quản lý?", "The old LaunchAgent (com.local.ezviz-monitor) still starts at login. Let the app take over?")) {
                    Button(L("Chuyển đổi…", "Switch…")) { confirmMigrate = true }
                }
            }
            if case let .error(message) = model.status {
                BannerRow(icon: "exclamationmark.triangle.fill", tint: .red, text: errorText(message)) {
                    Button(L("Mở log", "Open log")) { model.open(model.logDir) }
                }
            }
            if let text = model.banner {
                BannerRow(icon: "info.circle.fill", tint: .blue, text: MessageText.show(text)) {
                    Button(L("Đóng", "Close")) { model.banner = nil }
                }
            }
        }
        .confirmationDialog(L("Chuyển từ LaunchAgent cũ sang app?", "Switch from the old LaunchAgent to the app?"), isPresented: $confirmMigrate) {
            Button(L("Chuyển đổi", "Switch")) { Task { await model.migrateLaunchAgent() } }
            Button(L("Huỷ", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("App sẽ dừng LaunchAgent com.local.ezviz-monitor, chuyển file plist vào thư mục sao lưu (không xoá) và gỡ app phụ cũ chỉ dùng để mở thư mục dữ liệu. config.toml, .env và dữ liệu không bị thay đổi. Sau đó app tự giám sát mỗi khi mở.", "The app will stop the LaunchAgent com.local.ezviz-monitor, move its plist to a backup folder (not deleted), and remove the old helper app that only opened the data folder. config.toml, .env and your data are not changed. After that the app monitors whenever it is open."))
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

/// Chọn ngôn ngữ giao diện; có hiệu lực ngay. Nhãn viết cả hai thứ tiếng để ai cũng tìm được.
struct LanguagePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker(L("Ngôn ngữ (Language)", "Language (Ngôn ngữ)"),
               selection: Binding(get: { LanguageStore.shared.current }, set: { model.setLanguage($0) })) {
            ForEach(AppLanguage.allCases) { Text($0.name).tag($0) }
        }
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label(L("Chọn thư mục dự án", "Choose the project folder"), systemImage: "folder.badge.gearshape")
        } description: {
            Text(L("EZVIZ Monitor dùng lại cấu hình có sẵn: chọn thư mục có config.toml và .env (thư mục ezviz-monitor). Chưa có thì chạy lệnh setup theo docs/huong-dan-thiet-lap.md trước.", "EZVIZ Monitor uses your existing configuration: choose the folder that has config.toml and .env (the ezviz-monitor folder). If you have none, run the setup command first, as described in docs/huong-dan-thiet-lap.md."))
        } actions: {
            Button(L("Chọn thư mục…", "Choose folder…")) { model.chooseWorkspace() }
                .buttonStyle(.borderedProminent)
            LanguagePicker().fixedSize()
        }
    }
}
