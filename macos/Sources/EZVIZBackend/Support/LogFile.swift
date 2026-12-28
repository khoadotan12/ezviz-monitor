import Foundation

/// `ezviz-monitor.log`: xoay vòng 5 MB × 5 file, cùng định dạng dòng với bản Python. Nội dung đã được che secret ở `Log`.
final class LogFile: @unchecked Sendable {
    private let path: String
    private let maxBytes: Int
    private let backups: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size = 0
    private let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss,SSS"
        return f
    }()

    init(directory: String, maxBytes: Int = 5 * 1024 * 1024, backups: Int = 5) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        path = directory + "/ezviz-monitor.log"
        self.maxBytes = maxBytes
        self.backups = backups
        reopen()
    }

    private func reopen() {
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        handle = FileHandle(forWritingAtPath: path)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    func line(_ e: Log.Entry) -> String { "\(time.string(from: e.date)) \(e.level.rawValue) \(e.name): \(e.message)" }

    func write(_ entry: Log.Entry) {
        lock.withLock {
            let data = Data((line(entry) + "\n").utf8)
            if size > 0, size + data.count > maxBytes { rotate() }
            try? handle?.write(contentsOf: data)
            size += data.count
        }
    }

    private func rotate() {
        try? handle?.close()
        let fm = FileManager.default
        try? fm.removeItem(atPath: "\(path).\(backups)")
        for i in stride(from: backups - 1, through: 1, by: -1) { try? fm.moveItem(atPath: "\(path).\(i)", toPath: "\(path).\(i + 1)") }
        try? fm.moveItem(atPath: path, toPath: path + ".1")
        reopen()
    }
}
