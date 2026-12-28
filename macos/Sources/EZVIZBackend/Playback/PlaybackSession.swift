import Foundation

/// Giới hạn số luồng video mở cùng lúc giữa mọi tiến trình (tải tay, tự tải, cả bản Python): mỗi suất một file khoá.
/// Tiến trình chết thì nhân hệ điều hành tự nhả khoá.
struct StreamSlots: Sendable {
    static let maximum = 8
    let folder: String
    var count = maximum

    final class Slot: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32
        fileprivate init(_ fd: Int32) { self.fd = fd }
        func release() {
            lock.withLock {
                guard fd >= 0 else { return }
                flock(fd, LOCK_UN)
                close(fd)
                fd = -1
            }
        }
        deinit { release() }
    }

    func take() async throws -> Slot {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        while true {
            try Task.checkCancellation()
            for i in 0..<count {
                let fd = open("\(folder)/slot-\(i).lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw Files.posix() }
                if flock(fd, LOCK_EX | LOCK_NB) == 0 { return Slot(fd) }
                close(fd)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Mỗi lần chỉ một (hoặc vài) nơi được vào; chờ được huỷ.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    init(_ count: Int = 1) { free = count }

    func hold<T>(_ body: () async throws -> T) async throws -> T {
        while !lock.withLock({ if free > 0 { free -= 1; return true } else { return false } }) { try await Task.sleep(for: .milliseconds(50)) }
        defer { lock.withLock { free += 1 } }
        try Task.checkCancellation()
        return try await body()
    }
}

/// Một camera cho một lượt tải. Chỉ bước mở luồng chạy lần lượt, phần nhận video chạy song song.
/// Huỷ Task thì mọi luồng, ffmpeg và thời gian chờ đều dừng.
final class PlaybackSession: @unchecked Sendable {
    /// Kết quả một lần tải: `reason` rỗng là đủ.
    struct Fetched {
        var origin: Date
        var seconds: Double
        var spans: [Span]
        var reason: String
    }

    private let client: EzvizClient
    private let slots: StreamSlots
    let tools: VideoTools
    let retryDelay: @Sendable (Int) -> Double
    let encoders = Gate(2)
    private let opening = Gate()
    private let lock = NSLock()
    private var _limit: Int, _active = 0, _speed = 4, _offline = false
    var limit: Int { lock.withLock { _limit } }
    var active: Int { lock.withLock { _active } }
    var speed: Int { lock.withLock { _speed } }
    /// Chính Mac mất mạng trong lượt này.
    var offline: Bool { lock.withLock { _offline } }

    init(client: EzvizClient, slots: StreamSlots, limit: Int = StreamSlots.maximum, tools: VideoTools = FFmpeg(),
         retryDelay: @escaping @Sendable (Int) -> Double = { pow(2, Double($0 - 1)) }) {
        self.client = client
        self.slots = slots
        self.tools = tools
        self.retryDelay = retryDelay
        _limit = limit
    }

    func url(_ camera: Camera, _ start: Date, _ end: Date, source: Int = 2) async throws -> String {
        // Mã 10001 cũng dùng khi camera không hỗ trợ tốc độ này. Ở tốc độ 1× thì là lỗi thật.
        while true {
            let speed = self.speed
            do { return try await client.playbackURL(camera, start, end, speed: speed, source: source) } catch let error as EzvizError
                where error.code == "10001" && speed > 1 { lock.withLock { _speed = min(_speed, speed / 2) } }
        }
    }

    func withStream<T>(_ camera: Camera, _ start: Date, _ end: Date, source: Int = 2, _ body: (HTTPStream) async throws -> T) async throws -> T {
        let (slot, stream) = try await opening.hold {
            while active >= limit { try await Task.sleep(for: .milliseconds(50)) }
            let slot = try await slots.take()
            do {
                let url = try await self.url(camera, start, end, source: source)
                let stream: HTTPStream
                do {
                    stream = try await client.http.stream(url, timeout: 18)
                    if !(200..<300).contains(stream.status) {
                        stream.cancel()
                        throw NetworkError(description: "HTTP \(stream.status)", kind: .http(stream.status))
                    }
                } catch let error as NetworkError where error.kind == .timeout || error.kind == .http(503) {
                    // Đầu đọc thẻ nhớ bận có thể nhận địa chỉ nhưng không gửi gì. Giảm số luồng, không đụng luồng đang chạy tốt.
                    lock.withLock { _limit = max(1, min(_limit, _active)) }
                    throw PlaybackError("Chờ luồng quá lâu hoặc camera đang bận.")
                }
                lock.withLock { _active += 1 }
                return (slot, stream)
            } catch {
                slot.release()
                throw error
            }
        }
        defer {
            stream.cancel()
            slot.release()
            lock.withLock { _active -= 1 }
        }
        return try await body(stream)
    }

    /// Lưu `seconds` giây video vào `path`; chỉ ném lỗi khi bị huỷ hoặc không ghi được file.
    func save(_ camera: Camera, _ start: Date, _ end: Date, to path: String, seconds: Double, minimum: Double, source: Int = 2,
              progress: @escaping (Double) -> Void = { _ in }) async throws -> (recorded: Double, spans: [Span], reason: String) {
        var writer: FLVWriter?, recorded = 0.0, reason = ""
        do {
            recorded = try await withStream(camera, start, end, source: source) { stream in
                let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw Files.posix() }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                defer { try? file.close() }
                let w = FLVWriter(out: file, seconds: seconds, minimum: minimum, progress: progress)
                writer = w
                for try await chunk in stream.chunks {
                    try Task.checkCancellation()
                    if try w.feed(chunk) { return w.recorded }
                }
                try Task.checkCancellation()
                return try w.finish()
            }
        } catch let error as NetworkError {
            try Task.checkCancellation()
            switch error.kind {
            case let .http(status): reason = "HTTP \(status) khi tải video."
            case .timeout:
                // Máy chủ giữ kết nối sau khung hình cuối cũng được, miễn là đã đủ thời lượng và không đứt đoạn.
                if let spans = writer?.spans, spans.count == 1, spans[0].begin == 0, spans[0].end >= minimum - 0.25 {
                    recorded = spans[0].end
                } else {
                    reason = "Chờ luồng quá lâu."
                }
            case .offline:
                lock.withLock { _offline = true }
                fallthrough
            case .other: reason = "Mất kết nối khi tải video."
            }
        } catch let error as EzvizError {
            reason = "EZVIZ từ chối yêu cầu, mã \(error.code)."
        } catch let error as PlaybackError {
            reason = error.description
        }
        let spans = writer?.spans ?? []
        if spans.count > 1, reason.isEmpty { reason = "Mốc hình bị gián đoạn." }
        return (reason.isEmpty ? recorded : minimum, spans, reason)
    }

    static let padding: TimeInterval = 4

    /// Tải [start, end) kèm phần đệm đầu và cuối: phát lại thẻ nhớ hay nhảy về khung chính trước đó.
    func download(_ camera: Camera, _ start: Date, _ end: Date, to path: String, progress: @escaping (Double) -> Void) async throws -> Fetched {
        let midnight = ShopTime.at(ShopTime.day(start), minutes: 0)
        let a = max(midnight, start - Self.padding)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let b = min(ShopTime.at(ShopTime.day(end), minutes: 0) + 86_399, end + 2 * Self.padding, now)
        // Luồng có thể bắt đầu sớm hơn `a`: đọc hết phần đệm cuối để đoạn cần lấy vẫn nằm trong file.
        let target = end.timeIntervalSince(a) + min(4, b.timeIntervalSince(end))
        let (seconds, spans, reason) = try await save(camera, a, b, to: path, seconds: max(target, b.timeIntervalSince(a)), minimum: target, progress: progress)
        return Fetched(origin: a, seconds: seconds, spans: spans, reason: reason)
    }
}
