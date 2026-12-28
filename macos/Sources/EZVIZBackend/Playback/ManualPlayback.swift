import Foundation

/// `playback <camera> <ngày> <từ> <đến> [--ipc]`: tải tay từ app hoặc Terminal, báo tiến độ bằng JSON trên stdout (003).
/// Không giữ khoá giám sát, chỉ đọc state DB để dùng lại token.
public enum ManualPlayback {
    /// Token làm mới chỉ nằm trong bộ nhớ.
    private final class BorrowedToken: TokenStore, @unchecked Sendable {
        private let path: String
        init(_ path: String) { self.path = path }
        func loadToken() throws -> EzvizToken? {
            guard let row = try StateReader(path: path).rows("SELECT access_token, area_domain, expire_at_ms FROM token WHERE id = 1", []).first
            else { return nil }
            return EzvizToken(access: row.text("access_token") ?? "", area: row.text("area_domain") ?? "", expireMS: row["expire_at_ms"]?.looseInt ?? 0)
        }
        func saveToken(_: EzvizToken) throws {}
    }

    struct Request { let camera: String, day: String, from: String, to: String }
    typealias Emit = @Sendable (_ phase: String, _ message: String, _ progress: Double) -> Void

    static func export(_ r: Request, paths: Paths, http: HTTPTransport = SystemHTTP(timeout: 12), tools: VideoTools = FFmpeg(),
                       retryDelay: (@Sendable (Int) -> Double)? = nil, emit: @escaping Emit) async throws {
        let config = try Config.load(project: paths.project)
        guard let camera = config.enabledCameras.first(where: { $0.name == r.camera }) else {
            throw PlaybackError("Camera không tồn tại hoặc đã tắt trong cài đặt.")
        }
        guard let start = ShopTime.make("\(r.day)T\(r.from)"), let end = ShopTime.make("\(r.day)T\(r.to)") else {
            throw PlaybackError("Ngày hoặc giờ không hợp lệ.")
        }
        if end > Date() - 2 * PlaybackSession.padding { throw PlaybackError("Chọn đoạn đã ghi xong ít nhất 8 giây trước.") }
        let parts = try PlaybackDownloader.chunks(start, end)
        guard FFmpeg.available else { throw PlaybackError("Cần cài ffmpeg và ffprobe trên Mac (brew install ffmpeg).") }
        let folder = "\(config.dataDir)/playback/\(camera.name)/\(r.day)"
        try PlaybackDownloader.prepare(folder)
        // Vẫn chạy khi gần hết chỗ: có thể mọi đoạn đều đã tải trước đó.
        let room = Int((DataFolder(folder).exactFreeGB() ?? 0) - config.minFreeGB)
        let client = EzvizClient(secrets: try Secrets.load(project: paths.project), http: http, store: BorrowedToken(paths.stateDB),
                                 nowMS: { Int(Date().timeIntervalSince1970 * 1000) })
        let slots = StreamSlots(folder: paths.stateDir + "/playback-slots"), limit = max(1, min(StreamSlots.maximum, parts.count, room))
        let session = retryDelay.map { PlaybackSession(client: client, slots: slots, limit: limit, tools: tools, retryDelay: $0) }
            ?? PlaybackSession(client: client, slots: slots, limit: limit, tools: tools)
        let outcomes = try await PlaybackDownloader(session: session, camera: camera, folder: folder, minFreeGB: config.minFreeGB, report: emit).run(parts)
        let gaps = outcomes.reduce(0) { $0 + $1.missing.count }
        if gaps > 0 {
            throw PlaybackError("Đã xử lý xong. Bỏ qua \(gaps) khoảng còn thiếu. Xem chi tiết trong Các khoảng bị thiếu.")
        }
        emit("done", "\(camera.name) · \(r.day) · \(r.from)–\(r.to) · Đã có đủ \(parts.count) khoảng video.", 1)
    }

    /// Mã thoát: 0 đủ, 1 lỗi hoặc còn thiếu, 130 bị huỷ.
    static func run(emit: Emit, _ work: () async throws -> Void) async -> Int32 {
        do {
            try await work()
            return ExitCode.ok
        } catch {
            if Task.isCancelled || error is CancellationError {
                emit("cancelled", "Đã hủy. Các đoạn tải xong vẫn được giữ.", 0)
                return 130
            }
            switch error {
            case let error as PlaybackError: emit("error", error.description, 0)
            case let error as EzvizError: emit("error", "EZVIZ từ chối yêu cầu, mã \(error.code).", 0)
            case is NetworkError: emit("error", "Lỗi kết nối EZVIZ. Kiểm tra mạng rồi thử lại.", 0)
            // Lỗi lạ có thể chứa địa chỉ có chữ ký: chỉ nêu loại lỗi.
            default: emit("error", "Không thể tải video (\(type(of: error))). Kiểm tra cấu hình, thẻ nhớ và ổ đĩa.", 0)
            }
            return ExitCode.error
        }
    }

    /// nil nếu tham số sai.
    public static func run(arguments: [String], paths: Paths) async -> Int32? {
        let ipc = arguments.contains("--ipc"), values = arguments.filter { $0 != "--ipc" }
        guard values.count == 4 else { return nil }
        signal(SIGPIPE, SIG_IGN)
        umask(0o077)
        let lock = NSLock()
        let emit: Emit = { phase, message, progress in
            let line = JSONValue.object(["type": .string("playback"), "phase": .string(phase), "message": .string(Redactor.redact(message)),
                                         "progress": .double(progress)]).data() + Data("\n".utf8)
            lock.withLock { try? FileHandle.standardOutput.write(contentsOf: line) }
        }
        let request = Request(camera: values[0], day: values[1], from: values[2], to: values[3])
        let task = Task { await run(emit: emit) { try await export(request, paths: paths, emit: emit) } }
        var sources: [DispatchSourceProtocol] = []
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { task.cancel() }
            source.resume()
            sources.append(source)
        }
        // App chỉ gửi lệnh dừng; stdin đóng nghĩa là app đã thoát.
        if ipc { Thread.detachNewThread { var byte: UInt8 = 0; _ = read(0, &byte, 1); task.cancel() } }
        let code = await task.value
        sources.forEach { $0.cancel() }
        return code
    }
}
