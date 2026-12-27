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
                Text(L("Camera", "Cameras")).font(.title3.weight(.semibold))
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
                    Text(L("Chưa có dữ liệu camera.", "No camera data yet."))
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
    @State private var confirmClosed = false

    var body: some View {
        @Bindable var model = model
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                OpeningBadge().font(.title3.weight(.semibold))
                // Đang giám sát bình thường thì không cần ghi gì; chỉ báo khi chưa chạy.
                if model.status != .running {
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }
                if closed {
                    Text(L("Không tự chụp ảnh, không tự tải video. Vẫn chụp và tải tay được.",
                           "No automatic photos or video downloads. You can still capture and download by hand."))
                        .font(.callout).foregroundStyle(.secondary)
                    if let hours = model.openingHours, !hours.isPastClosing(Date()) {
                        Text(L("Tới \(hours.closingText) chưa mở cửa lại thì video và ảnh tự chụp hôm nay sẽ bị xoá.",
                               "Today's videos and automatic photos will be deleted at \(hours.closingText) unless you reopen."))
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                if let next = model.state?.upcomingClosed, !next.isEmpty {
                    Text(L("Sắp nghỉ: ", "Closing on: ") + next.prefix(3).map(\.text).joined(separator: ", ")
                         + (next.count > 3 ? "…" : ""))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if model.state != nil {
                VStack(alignment: .trailing, spacing: 8) {
                    Button {
                        if closed { Task { await model.setClosedToday(false) } } else { confirmClosed = true }
                    } label: {
                        Label(closed ? L("Mở cửa lại", "Reopen today") : L("Hôm nay nghỉ", "Closed today"),
                              systemImage: closed ? "storefront" : "calendar.badge.minus")
                    }
                    .disabled(model.status != .running || model.closedBusy)
                    Button { model.planningClosedDays = true } label: {
                        Label(L("Đặt lịch nghỉ…", "Plan closed days…"), systemImage: "calendar")
                    }
                }
            }
        }
        .confirmationDialog(L("Hôm nay quán nghỉ?", "Closed today?"), isPresented: $confirmClosed) {
            Button(L("Hôm nay nghỉ", "Closed today"), role: .destructive) { Task { await model.setClosedToday(true) } }
            Button(L("Huỷ", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.closedTodayWarning)
        }
        .sheet(isPresented: $model.planningClosedDays) { ClosedDaysSheet() }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private var closed: Bool { model.state?.isClosedToday == true }

    private var statusText: String {
        if model.launchAgent?.running == true { return L("Chờ chuyển LaunchAgent cũ sang app", "Waiting to switch from the old LaunchAgent") }
        if model.workspace == nil { return L("Chưa chọn thư mục dự án", "No project folder chosen") }
        switch model.status {
        case .error: return L("Giám sát đang lỗi", "Monitoring has an error")
        case .stopping: return L("Đang dừng giám sát…", "Stopping monitoring…")
        default: return L("Đang bật giám sát…", "Starting monitoring…")
        }
    }
}

private struct MetricsGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.state
        let m = s?.media
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
            Metric(title: L("Ảnh hôm nay / tổng", "Photos today / total"), value: m.map { "\($0.snapshotsToday) / \($0.snapshotsTotal)" } ?? "—",
                   icon: "photo")
            Metric(title: L("Video hôm nay / tổng", "Videos today / total"), value: m.map { "\($0.playbackToday) / \($0.playbackTotal)" } ?? "—",
                   icon: "film")
            Metric(title: m.map { L("Ngày mai hỏi xoá (\($0.deleteDay))", "To delete tomorrow (\($0.deleteDay))") } ?? L("Ngày mai hỏi xoá", "To delete tomorrow"),
                   value: m.map { L("\($0.snapshotsDeleteTomorrow) ảnh, \($0.playbackDeleteTomorrow) video",
                                      plural($0.snapshotsDeleteTomorrow, "photo") + ", "
                                          + plural($0.playbackDeleteTomorrow, "video")) } ?? "—",
                   icon: "trash")
            Metric(title: L("Dung lượng dữ liệu", "Data size"), value: s.map { ByteText.string($0.storageBytes) } ?? "—",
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
                            Text(L("Cửa", "Door")).font(.caption2.weight(.semibold))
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
            .help(L("Xem ảnh lớn", "View larger"))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text(L("Chụp gần nhất", "Last capture")).foregroundStyle(.secondary)
                    Text(TimeText.short(TimeText.parse(camera.lastCaptureAt))).monospacedDigit()
                }
                GridRow {
                    Text(L("Lần chụp tới", "Next capture")).foregroundStyle(.secondary)
                    Text(camera.enabled ? TimeText.short(TimeText.parse(camera.nextCaptureAt)) : "—").monospacedDigit()
                }
                GridRow {
                    Text(L("Chu kỳ", "Interval")).foregroundStyle(.secondary)
                    Text(TimeText.interval(camera.snapshotSeconds) + (camera.snapshotSeconds > 0 ? L(" (giờ mở cửa)", " (opening hours)") : ""))
                }
            }
            .font(.callout)
            if let auto = camera.autoPlayback, auto.enabled {
                AutoPlaybackRow(status: auto, camera: camera.name)
            }
            if let err = camera.lastError, model.captureNotes[camera.name] == nil {
                Label(MessageText.show(err), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .lineLimit(3)
            }
            if let note = model.captureNotes[camera.name] {
                Label(MessageText.show(note.text), systemImage: note.ok ? "checkmark.circle" : "xmark.octagon")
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
                        Label(L("Chụp ngay", "Capture now"), systemImage: "camera")
                    }
                }
                .disabled(model.status != .running || !camera.enabled || model.captureInFlight.contains(camera.name))
                Button {
                    if let dir = model.dataDir?.appendingPathComponent("snapshots/\(camera.name)") { model.open(dir) }
                } label: { Label(L("Mở thư mục ảnh", "Open photo folder"), systemImage: "folder") }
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
    private var closed: Bool { model.state?.isClosedToday == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "film.stack").foregroundStyle(.secondary)
                Text(L("Video thẻ nhớ", "SD card video")).font(.caption.weight(.semibold))
                Text(closed ? L("hôm nay nghỉ", "closed today")
                    : L("\(status.todayDone)/\(status.todayWindows) khung hôm nay",
                        "\(status.todayDone)/\(status.todayWindows) windows today"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button {
                    if let dir = model.dataDir?.appendingPathComponent("playback/\(camera)") { model.open(dir) }
                } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless)
                .help(L("Mở thư mục video thẻ nhớ của \(camera)", "Open the SD card video folder of \(camera)"))
            }
            if let cur = status.current {
                ProgressView(value: cur.progress) {
                    Text(L("Đang tải \(cur.window)", "Downloading \(cur.window)")).font(.caption)
                } currentValueLabel: {
                    Text(MessageText.show(cur.message ?? "")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .controlSize(.small)
            } else if !closed, let reason = status.waitingReason {
                Label(L("Đang chờ: \(reason)", "Waiting: \(MessageText.show(reason))"), systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            } else if !closed, status.queued > 0 {
                Text(L("\(status.queued) khung đang chờ tải", plural(status.queued, "window") + " waiting to download")).font(.caption).foregroundStyle(.secondary)
            } else if let next = status.nextRunAt {
                Text(L("Lượt tới: ", "Next: ") + TimeText.short(TimeText.parse(next)))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if let last = status.last {
                Label(last.summary, systemImage: last.status == "done" ? "checkmark.circle"
                      : last.status == "partial" ? "exclamationmark.circle" : "xmark.octagon")
                    .font(.caption)
                    .foregroundStyle(last.status == "done" ? Color.secondary : last.status == "partial" ? .orange : .red)
                    .lineLimit(2)
            }
            if !closed, !status.gapsToday.isEmpty {
                Text(L("Còn thiếu hôm nay: ", "Still missing today: ") + status.gapsToday.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
                    .help(L("Đã thử lại hết lượt; khoảng này không có video trên thẻ hoặc không đọc được.", "All retries were used; the card has no video for this range or it cannot be read."))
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
        let (text, color): (String, Color) = !enabled ? (L("Đã tắt", "Off"), .secondary)
            : online == true ? ("Online", .green) : online == false ? ("Offline", .red) : (L("Chưa rõ", "Unknown"), .secondary)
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
                Button(L("Mở trong Finder", "Show in Finder")) { model.reveal(url) }
                Button(L("Mở bằng Xem trước", "Open in Preview")) { NSWorkspace.shared.open(url) }
                Button(L("Đóng", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
