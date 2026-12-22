import SwiftUI
import EZVIZMonitorCore

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var preview: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StatusHeader()
                MetricsGrid()
                Text("Camera").font(.title3.weight(.semibold))
                if let cams = model.state?.cameras, !cams.isEmpty {
                    // Mỗi hàng 2 thẻ, cùng mép trên và cùng chiều cao dù nội dung dài ngắn khác nhau.
                    ForEach(Array(stride(from: 0, to: cams.count, by: 2)), id: \.self) { i in
                        HStack(alignment: .top, spacing: 16) {
                            CameraCardView(camera: cams[i], preview: $preview)
                            if i + 1 < cams.count {
                                CameraCardView(camera: cams[i + 1], preview: $preview)
                            } else if cams.count > 1 {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Chưa có dữ liệu camera.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .sheet(item: $preview) { url in ImagePreview(url: url) }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

private struct StatusHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                OpeningBadge().font(.title3.weight(.semibold))
                // Đang giám sát bình thường thì không cần ghi gì; chỉ báo khi chưa chạy.
                if model.status != .running {
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private var statusText: String {
        if model.launchAgent?.running == true { return "Chờ chuyển LaunchAgent cũ sang app" }
        if model.workspace == nil { return "Chưa chọn thư mục dự án" }
        switch model.status {
        case .error: return "Giám sát đang lỗi"
        case .stopping: return "Đang dừng giám sát…"
        default: return "Đang bật giám sát…"
        }
    }
}

private struct MetricsGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.state
        let m = s?.media
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
            Metric(title: "Ảnh hôm nay / tổng", value: m.map { "\($0.snapshotsToday) / \($0.snapshotsTotal)" } ?? "—",
                   icon: "photo")
            Metric(title: "Video hôm nay / tổng", value: m.map { "\($0.playbackToday) / \($0.playbackTotal)" } ?? "—",
                   icon: "film")
            Metric(title: m.map { "Ngày mai xoá (\($0.deleteDay))" } ?? "Ngày mai xoá",
                   value: m.map { "\($0.snapshotsDeleteTomorrow) ảnh, \($0.playbackDeleteTomorrow) video" } ?? "—",
                   icon: "trash")
            Metric(title: "Dung lượng dữ liệu", value: s.map { ByteText.string($0.storageBytes) } ?? "—",
                   icon: "internaldrive")
        }
    }
}

private struct Metric: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct CameraCardView: View {
    @Environment(AppModel.self) private var model
    let camera: CameraState
    @Binding var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(camera.name).font(.headline)
                        if camera.door {
                            Text("Cửa").font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.blue.opacity(0.15), in: Capsule())
                        }
                    }
                    .frame(height: 18)
                    Text([camera.model, camera.doorDescription].compactMap { $0?.isEmpty == false ? $0 : nil }
                        .joined(separator: " · ").ifEmpty("—"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                OnlineBadge(online: camera.online, enabled: camera.enabled).frame(height: 18)
            }
            Button { preview = model.imageURL(camera.lastCaptureImage) } label: {
                AsyncThumbnail(url: model.imageURL(camera.lastCaptureImage), maxPixel: 640)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(camera.lastCaptureImage == nil)
            .help("Xem ảnh lớn")
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Chụp gần nhất").foregroundStyle(.secondary)
                    Text(TimeText.short(TimeText.parse(camera.lastCaptureAt))).monospacedDigit()
                }
                GridRow {
                    Text("Lần chụp tới").foregroundStyle(.secondary)
                    Text(camera.enabled ? TimeText.short(TimeText.parse(camera.nextCaptureAt)) : "—").monospacedDigit()
                }
                GridRow {
                    Text("Chu kỳ").foregroundStyle(.secondary)
                    Text(TimeText.interval(camera.snapshotSeconds) + (camera.snapshotSeconds > 0 ? " (giờ mở cửa)" : ""))
                }
            }
            .font(.callout)
            if let auto = camera.autoPlayback, auto.enabled {
                AutoPlaybackRow(status: auto, camera: camera.name)
            }
            if let err = camera.lastError, model.captureNotes[camera.name] == nil {
                Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .lineLimit(3)
            }
            if let note = model.captureNotes[camera.name] {
                Label(note.text, systemImage: note.ok ? "checkmark.circle" : "xmark.octagon")
                    .font(.caption)
                    .foregroundStyle(note.ok ? .green : .red)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            HStack {
                Button {
                    Task { await model.captureNow(camera.name) }
                } label: {
                    if model.captureInFlight.contains(camera.name) {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Chụp ngay", systemImage: "camera")
                    }
                }
                .disabled(model.status != .running || !camera.enabled || model.captureInFlight.contains(camera.name))
                Button {
                    if let dir = model.dataDir?.appendingPathComponent("snapshots/\(camera.name)") { model.open(dir) }
                } label: { Label("Mở thư mục ảnh", systemImage: "folder") }
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .opacity(camera.enabled ? 1 : 0.6)
    }
}

/// Tự tải video thẻ nhớ (005): khung đang tải, lượt tới, kết quả gần nhất và khoảng còn thiếu hôm nay.
struct AutoPlaybackRow: View {
    @Environment(AppModel.self) private var model
    let status: AutoPlaybackStatus
    let camera: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "film.stack").foregroundStyle(.secondary)
                Text("Video thẻ nhớ").font(.caption.weight(.semibold))
                Text("\(status.todayDone)/\(status.todayWindows) khung hôm nay")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button {
                    if let dir = model.dataDir?.appendingPathComponent("playback/\(camera)") { model.open(dir) }
                } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless)
                .help("Mở thư mục video thẻ nhớ của \(camera)")
            }
            if let cur = status.current {
                ProgressView(value: cur.progress) {
                    Text("Đang tải \(cur.window)").font(.caption)
                } currentValueLabel: {
                    Text(cur.message ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .controlSize(.small)
            } else if let reason = status.waitingReason {
                Label("Đang chờ: \(reason)", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            } else if status.queued > 0 {
                Text("\(status.queued) khung đang chờ tải").font(.caption).foregroundStyle(.secondary)
            } else if let next = status.nextRunAt {
                Text("Lượt tới: \(TimeText.short(TimeText.parse(next)))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if let last = status.last {
                Label(last.summary, systemImage: last.status == "done" ? "checkmark.circle"
                      : last.status == "partial" ? "exclamationmark.circle" : "xmark.octagon")
                    .font(.caption)
                    .foregroundStyle(last.status == "done" ? Color.secondary : last.status == "partial" ? .orange : .red)
                    .lineLimit(2)
            }
            if !status.gapsToday.isEmpty {
                Text("Còn thiếu hôm nay: \(status.gapsToday.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
                    .help("Đã thử lại hết lượt; khoảng này không có video trên thẻ hoặc không đọc được.")
            }
        }
        .padding(8)
        .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct OnlineBadge: View {
    let online: Bool?
    var enabled = true

    var body: some View {
        let (text, color): (String, Color) = !enabled ? ("Đã tắt", .secondary)
            : online == true ? ("Online", .green) : online == false ? ("Offline", .red) : ("Chưa rõ", .secondary)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.caption.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }
}

struct ImagePreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let url: URL

    var body: some View {
        VStack(spacing: 0) {
            FullImage(url: url)
                .frame(minWidth: 640, idealWidth: 1000, minHeight: 360, idealHeight: 620)
                .background(.black)
            HStack {
                Text(url.lastPathComponent).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Mở trong Finder") { model.reveal(url) }
                Button("Mở bằng Xem trước") { NSWorkspace.shared.open(url) }
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
