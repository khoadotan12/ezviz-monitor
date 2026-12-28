import Foundation

/// Chạy ffmpeg và ffprobe; huỷ Task thì giết tiến trình con ngay.
enum Tool {
    struct Timeout: Error {}

    static func find(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        ((path ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"])
            .map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t = 0, killed = false
        let process = Process()
        func start() throws {
            try lock.withLock {
                if killed { throw CancellationError() }
                try process.run()
                pid = process.processIdentifier
            }
        }
        func finished() { lock.withLock { pid = 0 } }
        func kill() { lock.withLock { killed = true; if pid > 0 { Darwin.kill(pid, SIGKILL) } } }
    }

    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws -> (code: Int32, output: String) {
        guard let path = find(tool) else { throw PlaybackError("Cần cài ffmpeg và ffprobe trên Mac (brew install ffmpeg).") }
        let child = Child(), pipe = Pipe(), exited = DispatchSemaphore(value: 0)
        child.process.executableURL = URL(fileURLWithPath: path)
        child.process.arguments = arguments
        child.process.standardInput = FileHandle.nullDevice
        child.process.standardOutput = pipe
        child.process.standardError = FileHandle.nullDevice
        child.process.terminationHandler = { _ in
            child.finished()
            exited.signal()
        }
        let result: (Int32, String, Bool) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global().async {
                    do { try child.start() } catch { return done.resume(throwing: error) }
                    let expired = Flag(), timer = DispatchWorkItem { expired.set(); child.kill() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    exited.wait()
                    timer.cancel()
                    done.resume(returning: (child.process.terminationStatus, String(decoding: data, as: UTF8.self), expired.isSet))
                }
            }
        } onCancel: { child.kill() }
        try Task.checkCancellation()
        if result.2 { throw Timeout() }
        return (result.0, result.1)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Đọc thông tin và chuyển video; thay được trong test.
protocol VideoTools: Sendable {
    func info(_ path: String) async throws -> (codec: String, duration: Double)
    /// Chuyển sang MP4 H.264, trả về thời lượng thật.
    func convert(_ source: String, to target: String, seconds: Double, span: Span?) async throws -> Double
}

struct FFmpeg: VideoTools {
    static var available: Bool { Tool.find("ffmpeg") != nil && Tool.find("ffprobe") != nil }

    func info(_ path: String) async throws -> (codec: String, duration: Double) {
        let (code, text) = try await Tool.run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries",
                                                          "stream=codec_name,width,height,duration", "-of", "csv=p=0", path], timeout: 20)
        let row = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard code == 0, row.count == 4, let width = Int(row[1]), let height = Int(row[2]) else { throw PlaybackError("Không đọc được video.") }
        if (width, height) == (512, 288) { throw PlaybackError("Có thể là màn hình lỗi định dạng của EZVIZ.") }
        return (row[0], Double(row[3]) ?? 0)
    }

    func convert(_ source: String, to target: String, seconds: Double, span: Span?) async throws -> Double {
        guard ["h264", "hevc"].contains(try await info(source).codec) else { throw PlaybackError("Luồng không phải H.264 hoặc H.265.") }
        // Cắt trước khi ép số khung hình, không thì ffmpeg lấp chỗ thiếu bằng khung hình cuối và che mất khoảng thiếu.
        let trim = span.map { "trim=start=\($0.begin):end=\($0.end + 0.001),setpts=PTS-STARTPTS," } ?? ""
        let code: Int32
        do {
            code = try await Tool.run("ffmpeg", [
                "-v", "error", "-nostdin", "-xerror", "-i", source, "-t", "\(seconds)", "-map", "0:v:0", "-an",
                "-vf", trim + "scale=-2:min(720\\,ih),fps=12", "-c:v", "libx264", "-crf", "23", "-preset", "veryfast",
                "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-n", target,
            ], timeout: seconds * 2 + 60).code
        } catch is Tool.Timeout { throw PlaybackError("Chuyển video quá thời gian cho phép.") }
        guard code == 0 else { throw PlaybackError("Không giải mã được luồng thẻ nhớ.") }
        let (codec, duration) = try await info(target)
        guard codec == "h264", abs(duration - seconds) <= 0.5 else {
            throw PlaybackError("Thời lượng video không đúng (\(Text.gb(duration))/\(Text.gb(seconds)) giây).")
        }
        return duration
    }
}
