import Foundation

/// Log có tên giống bản Python (`ezviz_monitor.snapshot`…) để file log và mục Hoạt động trong app không đổi.
struct Log: Sendable {
    enum Level: String { case info = "INFO", warning = "WARNING", error = "ERROR" }
    struct Entry { let date: Date; let level: Level; let name: String; let message: String }

    let name: String
    init(_ name: String) { self.name = "ezviz_monitor." + name }

    func info(_ text: String) { Self.emit(.info, name, text) }
    func warning(_ text: String) { Self.emit(.warning, name, text) }
    func error(_ text: String) { Self.emit(.error, name, text) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sinks: [Int: (Entry) -> Void] = [:]
    nonisolated(unsafe) private static var nextID = 0

    static func addSink(_ sink: @escaping (Entry) -> Void) -> Int {
        lock.withLock { nextID += 1; sinks[nextID] = sink; return nextID }
    }
    static func removeSink(_ id: Int) { lock.withLock { _ = sinks.removeValue(forKey: id) } }

    private static func emit(_ level: Level, _ name: String, _ text: String) {
        let entry = Entry(date: Date(), level: level, name: name, message: Redactor.redact(text))
        for sink in lock.withLock({ Array(sinks.values) }) { sink(entry) }
    }
}
