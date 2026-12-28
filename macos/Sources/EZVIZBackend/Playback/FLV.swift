import Foundation

struct PlaybackError: Error, CustomStringConvertible {
    let description: String
    /// Mac mất mạng hoặc vừa ngủ: không tính là một lần thử.
    var networkLost = false
    init(_ description: String, networkLost: Bool = false) { self.description = description; self.networkLost = networkLost }
}

/// Một khoảng video liền mạch, tính bằng giây từ khung hình đầu tiên.
struct Span: Equatable, Sendable {
    var begin: Double
    var end: Double
}

/// Chỉ ghi các tag FLV nguyên vẹn, dừng theo đồng hồ của video chứ không theo lúc hết HTTP.
/// Khoảng video nhảy cóc được ghi lại trong `spans` để tải bù.
final class FLVWriter {
    private let out: FileHandle
    private let seconds: Double
    private let minimum: Double
    private let progress: (Double) -> Void
    private var buffer: [UInt8] = []
    private var header = false
    private var first: Double?
    private var previous: Double?
    private var written = 0
    private var reported = -1
    private let deadline: TimeInterval
    private(set) var spans: [Span] = []

    /// Dừng khi đủ `seconds`; luồng hết sớm hơn thì phải có ít nhất `minimum` giây.
    init(out: FileHandle, seconds: Double, minimum: Double, progress: @escaping (Double) -> Void = { _ in }) {
        self.out = out
        self.seconds = seconds
        self.minimum = minimum
        self.progress = progress
        deadline = ProcessInfo.processInfo.systemUptime + seconds * 2 + 45
    }

    private func number(_ at: Int, _ count: Int) -> Int { buffer[at..<at + count].reduce(0) { $0 << 8 + Int($1) } }

    /// Trả về true khi đã đủ thời lượng.
    func feed(_ data: Data) throws -> Bool {
        if ProcessInfo.processInfo.systemUptime > deadline || Double(written) > (seconds + 10) * 2_000_000 {
            throw PlaybackError("Luồng quá chậm hoặc quá lớn.")
        }
        buffer += data
        var at = 0, keep = 0  // [keep, at) là các tag hợp lệ chưa ghi
        func flush() throws {
            if at > keep { try out.write(contentsOf: Data(buffer[keep..<at])) }
            written += at - keep
            keep = at
        }
        defer { buffer.removeFirst(at) }
        if !header {
            guard buffer.count >= 13 else { return false }
            guard Array(buffer[0..<4]) == [0x46, 0x4C, 0x56, 1], number(5, 4) == 9 else { throw PlaybackError("Phản hồi không phải video FLV.") }
            at = 13
            header = true
        }
        do {
            while buffer.count - at >= 11 {
                let size = number(at + 1, 3) + 15
                if buffer.count - at < size { break }
                guard number(at + size - 4, 4) == size - 4 else { throw PlaybackError("Dữ liệu FLV bị lỗi.") }
                // EZVIZ lặp lại cấu hình codec (gói loại 0, mốc 0) ở khung chính. Chỉ gói hình (loại 1) mới tính thời gian.
                if buffer[at] == 9, size >= 17, buffer[at + 12] == 1 {
                    let t = Double(Int(buffer[at + 7]) << 24 + number(at + 4, 3)) / 1000
                    let start = first ?? t
                    first = start
                    // Đồng hồ chạy lùi thì mọi mốc sau đó không còn chắc; giữ phần đầu còn đúng.
                    if let previous, t < previous - 1 { throw PlaybackError("Đồng hồ video bị đặt lại.") }
                    if spans.isEmpty || t - (previous ?? t) > 2 { spans.append(Span(begin: t - start, end: t - start)) }
                    spans[spans.count - 1].end = max(spans[spans.count - 1].end, min(seconds, t - start))
                    previous = t
                    if Int(t - start) > reported {
                        reported = Int(t - start)
                        progress(min(1, (t - start) / seconds))
                    }
                    if t - start >= seconds {
                        at += size
                        try flush()
                        return true
                    }
                }
                at += size
            }
        } catch {
            try flush()
            throw error
        }
        try flush()
        return false
    }

    /// Thời lượng đã ghi, tính từ khung hình đầu.
    var recorded: Double { (previous ?? 0) - (first ?? 0) }

    func finish() throws -> Double {
        if recorded < minimum - 0.25 {
            throw PlaybackError("Luồng dừng sớm ở \(Text.gb(recorded))/\(Text.gb(minimum)) giây.")
        }
        return recorded
    }
}
