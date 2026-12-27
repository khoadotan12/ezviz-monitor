import Foundation

/// Khoá `run.lock` dùng chung với bản Python (001 FR-004). Bước 1 chỉ hỏi có ai đang giữ không.
public enum MonitorLock {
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
