import SwiftUI
import EZVIZMonitorCore

@MainActor
@Observable
final class PlaybackModel {
    private let worker = BackendProcess()
    var camera = ""
    var date = Date()
    var from = PlaybackRequest.calendar.startOfDay(for: Date()).addingTimeInterval(6*3600)
    var to = PlaybackRequest.calendar.startOfDay(for: Date()).addingTimeInterval(6*3600 + 60)
    var running = false
    var cancelling = false
    var message = ""
    var progress = 0.0
    var failed = false
    var refresh = 0
    /// Lượt tải đang chạy (camera, ngày, khung giờ). Form chọn ngày vẫn đổi được trong lúc tải để xem ngày khác.
    private(set) var active: PlaybackRequest?
    private var gaps: [String] = []
    private var generation = UUID()

    func start(_ request: PlaybackRequest, workspace: URL) {
        guard !running, !worker.isRunning else { return }
        let id = UUID()
        generation = id
        active = request
        gaps = []
        running = true
        cancelling = false
        failed = false
        progress = 0
        message = "Đang kết nối với EZVIZ…"
        worker.onMessage = { [weak self] msg in
            guard case let .playback(event) = msg else { return }
            Task { @MainActor in
                guard let self, self.generation == id, !self.cancelling else { return }
                if event.phase == "gap" { self.gaps.append(event.message) }
                self.message = event.message
                self.progress = max(self.progress, event.progress)
                self.failed = event.phase == "error"
                if ["segment", "partial", "gap"].contains(event.phase) { self.refresh += 1 }
            }
        }
        worker.onExit = { [weak self] code, _ in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if self.cancelling || code == 130 {
                    self.message = "Đã hủy. Các đoạn đã tải xong vẫn được giữ."
                } else if code != 0 && !self.failed {
                    self.message = "Không tải được video. Kiểm tra kết nối và thử lại."
                    self.failed = true
                } else if code == 0 {
                    self.progress = 1
                }
                self.cancelling = false
                self.running = false
                self.refresh += 1
            }
        }
        do {
            try worker.start(workspace: workspace, playback: request)
        } catch {
            running = false
            active = nil
            failed = true
            message = error.localizedDescription
        }
    }

    var missing: String { gaps.map(MessageText.show).joined(separator: "\n") }

    func cancel() async {
        guard running else { return }
        cancelling = true
        message = "Đang đóng các luồng tải…"
        // A relay that hasn't sent headers yet has an 18-second read timeout.
        await worker.stop(timeout: 21)
    }
}

struct PlaybackView: View {
    @Environment(AppModel.self) private var model
    @Bindable var job: PlaybackModel
    @State private var files: [PlaybackFile] = []
    @State private var confirmation: PlaybackRequest?

    private var cameras: [String] {
        model.state?.cameras.filter(\.enabled).map(\.name) ??
            model.settings?.cameras.filter(\.enabled).map(\.name) ?? []
    }

    private var folder: URL? {
        guard cameras.contains(job.camera), let data = model.dataDir else { return nil }
        return data.appending(path: "playback").appending(path: job.camera)
            .appending(path: PlaybackRequest.dayString(job.date))
    }

    private var request: PlaybackRequest? {
        PlaybackRequest(camera: job.camera, date: job.date, from: job.from, to: job.to)
    }

    /// Đang xem đúng camera và ngày của lượt tải đang chạy.
    private var isViewingActive: Bool {
        guard let a = job.active else { return true }
        return a.camera == job.camera && a.day == PlaybackRequest.dayString(job.date)
    }

    /// Thông báo của lượt tải gần nhất; xem ngày/camera khác thì ghi rõ lượt tải đó là của ngày nào.
    private var messageText: String {
        guard let a = job.active, !isViewingActive else { return MessageText.show(job.message) }
        return "\(a.camera) \(Self.displayDay(a.day)) \(a.begin)–\(a.finish): \(MessageText.show(job.message))"
    }

    private var viewedDay: String { Self.displayDay(PlaybackRequest.dayString(job.date)) }

    private func showActive(_ a: PlaybackRequest) {
        job.camera = a.camera
        if let d = Self.dayFormatter.date(from: a.day) { job.date = d }
    }

    private static func estimate(_ r: PlaybackRequest) -> String {
        let time = TimeText.duration(Double(r.seconds)), size = ByteText.string(Int64(r.seconds) * 140_000)
        return L("\(r.segmentCount) đoạn, tối đa \(r.streamLimit) luồng song song. App thử 4× và tự giảm tốc độ hoặc số luồng nếu cần.\nỞ 1 luồng 1×, thời gian tải khoảng \(time). Lưu lượng dự kiến \(size) tùy cảnh. Giữ Mac thức trong lúc tải.",
                 "\(plural(r.segmentCount, "segment")), up to \(plural(r.streamLimit, "stream")) at once. The app tries 4× and lowers the speed or the number of streams if needed.\nWith 1 stream at 1× the download takes about \(time). Expected traffic is \(size), depending on the scene. Keep the Mac awake while downloading.")
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = PlaybackRequest.zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "2026-12-21" → "21/12/2026".
    static func displayDay(_ day: String) -> String {
        let p = day.split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])/\(p[0])" : day
    }

    private func download(_ r: PlaybackRequest) {
        if let workspace = model.workspace { job.start(r, workspace: workspace) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("Camera", selection: $job.camera) {
                            if !cameras.contains(job.camera) { Text(L("Chọn camera", "Choose a camera")).tag(job.camera) }
                            ForEach(cameras, id: \.self) { Text($0).tag($0) }
                        }.frame(maxWidth: 230)
                        Spacer()
                        DatePicker(L("Ngày", "Date"), selection: $job.date, in: ...Date(), displayedComponents: .date)
                            .fixedSize()
                        Button(L("Hôm nay", "Today")) { job.date = Date() }
                    }
                    HStack {
                        Text(L("Từ", "From"))
                        ClockPicker(value: $job.from).fixedSize().accessibilityLabel(L("Từ", "From"))
                        Text(L("đến", "to"))
                        ClockPicker(value: $job.to).fixedSize().accessibilityLabel(L("đến", "to"))
                        Spacer()
                        Text(L("Giờ Việt Nam", "Vietnam time")).foregroundStyle(.secondary)
                    }
                }.padding(10)
            }
            .environment(\.timeZone, PlaybackRequest.zone)
            .environment(\.locale, LanguageStore.shared.current.locale)
            HStack {
                if let r = request {
                    Text(TimeText.duration(Double(r.seconds)) + L(" · \(r.segmentCount) đoạn · tối đa \(r.streamLimit) luồng",
                        " · \(plural(r.segmentCount, "segment")) · up to \(plural(r.streamLimit, "stream"))"))
                } else {
                    Text(cameras.isEmpty ? L("Chưa có camera đang bật.", "No camera is turned on.") :
                        L("Chọn giờ kết thúc sau giờ bắt đầu và cách hiện tại ít nhất 8 giây.", "Choose an end time after the start time and at least 8 seconds ago."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    guard let r = request else { return }
                    if r.seconds > 300 { confirmation = r } else { download(r) }
                } label: {
                    Label(job.failed && !job.running ? L("Thử tải lại", "Try again") : L("Tải video thẻ nhớ", "Download SD card video"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(request == nil || folder == nil || job.running)
                .help(job.running ? L("Đang có lượt tải khác. Chờ tải xong hoặc hủy để tải khoảng này.", "Another download is running. Wait for it or cancel it to download this range.") : L("Tải video từ thẻ nhớ", "Download video from the SD card"))
            }
            if job.running, let a = job.active {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(L("Đang tải ", "Downloading ") + "\(a.camera) · \(Self.displayDay(a.day)) · \(a.begin)–\(a.finish)",
                                  systemImage: "arrow.down.circle")
                            Spacer()
                            if !isViewingActive {
                                Button(L("Xem ngày đang tải", "Go to the day being downloaded")) { showActive(a) }.buttonStyle(.link)
                            }
                        }
                        HStack {
                            ProgressView(value: job.progress)
                            Text(job.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            Button(L("Hủy tải", "Cancel download"), role: .cancel) { Task { await job.cancel() } }.disabled(job.cancelling)
                        }
                        if !isViewingActive {
                            Text(L("Bạn đang xem \(job.camera) ngày \(viewedDay): chỉ xem được video đã tải. Muốn tải khoảng này, chờ lượt tải trên xong hoặc hủy nó.",
                                   "You are viewing \(job.camera) on \(viewedDay): only downloaded videos can be played. To download this range, wait for the download above or cancel it."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(6)
                }
            }
            if !job.message.isEmpty {
                Text(messageText).foregroundStyle(job.failed ? Color.orange : Color.primary)
                    .textSelection(.enabled).lineLimit(3)
            }
            if !job.missing.isEmpty {
                DisclosureGroup(L("Các khoảng bị thiếu", "Missing ranges")) {
                    ScrollView { Text(job.missing).textSelection(.enabled) }.frame(maxHeight: 80)
                }
            }
            Divider()
            HStack {
                Text(L("Video đã tải (\(files.count))", "Downloaded videos (\(files.count))")).font(.headline)
                Spacer()
                Button { job.refresh += 1 } label: { Image(systemName: "arrow.clockwise") }.help(L("Làm mới", "Refresh"))
                Button(L("Mở thư mục", "Open folder")) { if let folder { model.open(folder) } }.disabled(folder == nil)
            }
            if files.isEmpty {
                ContentUnavailableView(L("Chưa có video", "No videos yet"), systemImage: "film",
                    description: Text(L("Chọn ngày và khoảng giờ còn lưu trên thẻ nhớ của camera.", "Choose a day and time range that is still on the camera's SD card.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(files) { file in
                    HStack(spacing: 12) {
                        Image(systemName: "film").foregroundStyle(.secondary)
                        Text(file.title).monospacedDigit()
                        Spacer()
                        Text(ByteText.string(file.bytes)).foregroundStyle(.secondary)
                        Button(L("Xem", "Play")) { NSWorkspace.shared.open(file.url) }
                        Button { model.reveal(file.url) } label: { Image(systemName: "folder") }
                            .help(L("Hiện trong Finder", "Show in Finder"))
                    }.padding(.vertical, 5).buttonStyle(.borderless)
                }.listStyle(.inset)
            }
            Text(L("App giữ các phần video đọc được và thử lại tối đa 3 lần cho phần thiếu trước khi bỏ qua. Giờ trên tên file có thể lệch vài giây. MP4 không tiếng, phát ở tốc độ bình thường.", "The app keeps the video it can read and retries missing parts up to 3 times before skipping them. Times in file names can be off by a few seconds. MP4 files have no sound and play at normal speed."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .onChange(of: cameras, initial: true) { _, names in
            if !job.running && !names.contains(job.camera) {
                job.camera = model.state?.cameras.first(where: { $0.enabled && $0.door })?.name ?? names.first ?? ""
            }
        }
        .task(id: "\(folder?.path ?? "")/\(job.refresh)/\(model.playbackSavedTick)") {
            guard let folder else { files = []; return }
            let result = await Task.detached { PlaybackFile.list(in: folder) }.value
            if !Task.isCancelled { files = result }
        }
        .alert(L("Tải nhiều đoạn video?", "Download several video segments?"), isPresented: Binding(get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }), presenting: confirmation) { r in
            Button(L("Tải video", "Download")) { download(r) }
            Button(L("Hủy", "Cancel"), role: .cancel) {}
        } message: { r in
            Text("\(r.camera) · \(r.day) · \(r.begin)–\(r.finish)\n" + Self.estimate(r))
        }
    }
}

/// SwiftUI's native macOS time picker omits seconds. Use AppKit for frame-range selection.
private struct ClockPicker: NSViewRepresentable {
    @Binding var value: Date
    @Environment(\.isEnabled) private var enabled

    final class Coordinator: NSObject {
        let value: Binding<Date>
        init(_ value: Binding<Date>) { self.value = value }
        @objc func update(_ sender: NSDatePicker) { value.wrappedValue = sender.dateValue }
    }

    func makeCoordinator() -> Coordinator { Coordinator($value) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.hourMinuteSecond]
        picker.timeZone = PlaybackRequest.zone
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.update(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        if picker.dateValue != value { picker.dateValue = value }
        picker.isEnabled = enabled
        picker.locale = LanguageStore.shared.current.locale
    }
}
