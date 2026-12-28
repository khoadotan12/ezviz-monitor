import Foundation

/// Khoá `run.lock` dùng chung với bản Python (001 FR-004, 100 FR-S07).
public final class MonitorLock {
    public struct Held: Error { public let pid: Int? }
    private var fd: Int32

    /// Giữ khoá tới khi `release()` hoặc tiến trình thoát.
    public init(path: String) throws {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StateError(description: "Không mở được file khoá \(path): \(String(cString: strerror(errno)))") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            fd = -1
            throw Held(pid: Self.holder(path).pid)
        }
        ftruncate(fd, 0)
        let pid = Array(String(getpid()).utf8)
        _ = write(fd, pid, pid.count)
    }

    public func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }

    public static func holder(_ path: String) -> (running: Bool, pid: Int?) {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return (false, nil) }
        defer { close(fd) }
        // Khoá chia sẻ, nhả ngay: chỉ để biết có tiến trình đang giữ khoá độc quyền hay không.
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return (false, nil)
        }
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return (true, Int(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 == 0 ? nil : $0 })
    }
}
