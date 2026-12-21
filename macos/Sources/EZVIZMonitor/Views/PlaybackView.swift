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
    private var gaps: [String] = []
    private var generation = UUID()

    func start(_ request: PlaybackRequest, workspace: URL) {
        guard !running, !worker.isRunning else { return }
        let id = UUID()
        generation = id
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
            failed = true
            message = error.localizedDescription
        }
    }

    var missing: String { gaps.joined(separator: "\n") }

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

    private func download(_ r: PlaybackRequest) {
        if let workspace = model.workspace { job.start(r, workspace: workspace) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("Camera", selection: $job.camera) {
                            if !cameras.contains(job.camera) { Text("Chọn camera").tag(job.camera) }
                            ForEach(cameras, id: \.self) { Text($0).tag($0) }
                        }.frame(maxWidth: 230)
                        Spacer()
                        DatePicker("Ngày", selection: $job.date, in: ...Date(), displayedComponents: .date)
                            .fixedSize()
                        Button("Hôm nay") { job.date = Date() }
                    }
                    HStack {
                        Text("Từ")
                        ClockPicker(value: $job.from).fixedSize().accessibilityLabel("Từ")
                        Text("đến")
                        ClockPicker(value: $job.to).fixedSize().accessibilityLabel("đến")
                        Spacer()
                        Text("Giờ Việt Nam").foregroundStyle(.secondary)
                    }
                }.padding(10).disabled(job.running)
            }
            .environment(\.timeZone, PlaybackRequest.zone)
            .environment(\.locale, Locale(identifier: "vi_VN"))
            HStack {
                if job.running {
                    ProgressView(value: job.progress)
                    Text(job.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    Button("Hủy tải", role: .cancel) { Task { await job.cancel() } }.disabled(job.cancelling)
                } else {
                    if let r = request {
                        Text("\(TimeText.duration(Double(r.seconds))) · \(r.segmentCount) đoạn · tối đa \(r.streamLimit) luồng")
                    } else {
                        Text(cameras.isEmpty ? "Chưa có camera đang bật." :
                            "Chọn giờ kết thúc sau giờ bắt đầu và cách hiện tại ít nhất 8 giây.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        guard let r = request else { return }
                        if r.seconds > 300 { confirmation = r } else { download(r) }
                    } label: {
                        Label(job.failed ? "Thử tải lại" : "Tải video thẻ nhớ", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(request == nil || folder == nil)
                }
            }
            if !job.message.isEmpty {
                Text(job.message).foregroundStyle(job.failed ? Color.orange : Color.primary)
                    .textSelection(.enabled).lineLimit(3)
            }
            if !job.missing.isEmpty {
                DisclosureGroup("Các khoảng bị thiếu") {
                    ScrollView { Text(job.missing).textSelection(.enabled) }.frame(maxHeight: 80)
                }
            }
            Divider()
            HStack {
                Text("Video đã tải (\(files.count))").font(.headline)
                Spacer()
                Button { job.refresh += 1 } label: { Image(systemName: "arrow.clockwise") }.help("Làm mới")
                Button("Mở thư mục") { if let folder { model.open(folder) } }.disabled(folder == nil)
            }
            if files.isEmpty {
                ContentUnavailableView("Chưa có video", systemImage: "film",
                    description: Text("Chọn ngày và khoảng giờ còn lưu trên thẻ nhớ của camera."))
            } else {
                List(files) { file in
                    HStack(spacing: 12) {
                        Image(systemName: "film").foregroundStyle(.secondary)
                        Text(file.title).monospacedDigit()
                        Spacer()
                        Text(ByteText.string(file.bytes)).foregroundStyle(.secondary)
                        Button("Xem") { NSWorkspace.shared.open(file.url) }
                        Button { model.reveal(file.url) } label: { Image(systemName: "folder") }
                            .help("Hiện trong Finder")
                    }.padding(.vertical, 5).buttonStyle(.borderless)
                }.listStyle(.inset)
            }
            Text("App giữ các phần video đọc được và thử lại tối đa 3 lần cho phần thiếu trước khi bỏ qua. Giờ trên tên file có thể lệch vài giây. MP4 không tiếng, phát ở tốc độ bình thường.")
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
        .alert("Tải nhiều đoạn video?", isPresented: Binding(get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }), presenting: confirmation) { r in
            Button("Tải video") { download(r) }
            Button("Hủy", role: .cancel) {}
        } message: { r in
            Text("\(r.camera) · \(r.day) · \(r.begin)–\(r.finish)\n\(r.segmentCount) đoạn, tối đa \(r.streamLimit) luồng song song. App thử 4× và tự giảm tốc độ hoặc số luồng nếu cần.\nỞ 1 luồng 1×, thời gian tải khoảng \(TimeText.duration(Double(r.seconds))). Lưu lượng dự kiến \(ByteText.string(Int64(r.seconds) * 140_000)) tùy cảnh. Giữ Mac thức trong lúc tải.")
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
        picker.locale = Locale(identifier: "vi_VN")
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.update(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        if picker.dateValue != value { picker.dateValue = value }
        picker.isEnabled = enabled
    }
}
