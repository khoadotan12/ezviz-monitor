import SwiftUI
import EZVIZMonitorCore

struct GalleryView: View {
    @Environment(AppModel.self) private var model
    @State private var day = Date()
    @State private var camera: String = ""
    @State private var fromTime = Calendar.current.startOfDay(for: Date())
    @State private var toTime = Calendar.current.startOfDay(for: Date()).addingTimeInterval(24 * 3600 - 60)
    @State private var items: [SnapshotItem] = []
    @State private var cameras: [String] = []
    @State private var loading = false
    @State private var preview: URL?
    @State private var thumbSize: Double = 200

    private var query: GalleryQuery {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let cal = Calendar.current
        let from = cal.component(.hour, from: fromTime) * 60 + cal.component(.minute, from: fromTime)
        let to = cal.component(.hour, from: toTime) * 60 + cal.component(.minute, from: toTime)
        return GalleryQuery(date: f.string(from: day), camera: camera.isEmpty ? nil : camera,
                            fromMinute: min(from, to), toMinute: max(from, to))
    }

    var body: some View {
        VStack(spacing: 0) {
            filters
            Divider()
            content
        }
        .task(id: query) { await reload() }
        .sheet(item: $preview) { url in ImagePreview(url: url) }
    }

    private var filters: some View {
        HStack(spacing: 14) {
            DatePicker(L("Ngày", "Date"), selection: $day, displayedComponents: .date)
                .fixedSize()
            Picker("Camera", selection: $camera) {
                Text(L("Tất cả", "All")).tag("")
                ForEach(cameras, id: \.self) { Text($0).tag($0) }
            }
            .fixedSize()
            DatePicker(L("Từ", "From"), selection: $fromTime, displayedComponents: .hourAndMinute).fixedSize()
            DatePicker(L("đến", "to"), selection: $toTime, displayedComponents: .hourAndMinute).fixedSize()
            Menu(L("Khung giờ", "Time range")) {
                Button(L("Cả ngày", "All day")) { setRange(0, 24 * 60 - 1) }
                if let s = model.state, let a = TimeText.minutes(s.openStart), let b = TimeText.minutes(s.openEnd) {
                    Button(L("Giờ mở cửa (\(s.openStart)–\(s.openEnd))", "Opening hours (\(s.openStart)–\(s.openEnd))")) { setRange(a, b) }
                }
            }
            .fixedSize()
            Spacer()
            Slider(value: $thumbSize, in: 120...360) { Text(L("Cỡ", "Size")) }.frame(width: 120)
            Text(loading ? L("Đang tải…", "Loading…") : L("\(items.count) ảnh", plural(items.count, "photo"))).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        if items.isEmpty && !loading {
            ContentUnavailableView(L("Không có ảnh", "No photos"), systemImage: "photo.on.rectangle",
                                   description: Text(L("Không có ảnh nào khớp ngày, camera và khung giờ đã chọn.", "No photos match the chosen date, camera and time range.")))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                // LazyVGrid chỉ tạo ô (và ảnh thu nhỏ) khi ô sắp hiện ra.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbSize), spacing: 10)], spacing: 10) {
                    ForEach(items) { item in
                        Button { preview = item.url } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                AsyncThumbnail(url: item.url, maxPixel: Int(thumbSize * 2))
                                    .aspectRatio(16 / 9, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                HStack {
                                    Text(item.time).monospacedDigit()
                                    Spacer()
                                    Text(item.camera).foregroundStyle(.secondary)
                                }
                                .font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(L("Mở trong Finder", "Show in Finder")) { model.reveal(item.url) }
                            Button(L("Mở bằng Xem trước", "Open in Preview")) { NSWorkspace.shared.open(item.url) }
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func setRange(_ from: Int, _ to: Int) {
        let start = Calendar.current.startOfDay(for: Date())
        fromTime = start.addingTimeInterval(TimeInterval(from * 60))
        toTime = start.addingTimeInterval(TimeInterval(to * 60))
    }

    private func reload() async {
        guard let dir = model.dataDir else { items = []; return }
        loading = true
        let q = query
        let (found, cams) = await Task.detached(priority: .userInitiated) {
            (GalleryIndex.scan(dataDir: dir, query: q), GalleryIndex.cameras(dataDir: dir))
        }.value
        if Task.isCancelled { return }
        items = found
        cameras = cams
        loading = false
    }
}
