import Foundation

public struct PlaybackProgress: Decodable, Equatable, Sendable {
    public let phase: String
    public let message: String
    public let progress: Double
}

/// Combine the selected day and local clock values explicitly, regardless of the Mac's time zone.
public struct PlaybackRequest: Sendable, Equatable {
    public static let zone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    public static func dayString(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public let camera: String
    public let day: String
    public let begin: String
    public let finish: String
    public let seconds: Int
    public var segmentCount: Int { (seconds + 299) / 300 }
    public var streamLimit: Int { min(8, segmentCount) }
    /// Bản Python chạy module riêng; bản Swift dùng lệnh `playback`.
    public func arguments(_ launcher: BackendRuntime.Launcher) -> [String] {
        (launcher.prefix.isEmpty ? ["playback"] : ["-m", "ezviz_monitor.playback"]) + [camera, day, begin, finish, "--ipc"]
    }

    public init?(camera: String, date: Date, from: Date, to: Date, now: Date = Date()) {
        let cal = Self.calendar
        let midnight = cal.startOfDay(for: date)
        func clock(_ date: Date) -> (String, Int) {
            let c = cal.dateComponents([.hour, .minute, .second], from: date)
            return (String(format: "%02d:%02d:%02d", c.hour!, c.minute!, c.second!),
                    c.hour! * 3600 + c.minute! * 60 + c.second!)
        }
        let a = clock(from), b = clock(to)
        guard !camera.isEmpty, b.1 > a.1, midnight.addingTimeInterval(Double(b.1 + 8)) <= now else { return nil }
        self.camera = camera
        day = Self.dayString(date)
        begin = a.0
        finish = b.0
        seconds = b.1 - a.1
    }
}

public struct PlaybackFile: Identifiable, Sendable {
    public let url: URL
    public let title: String
    public let bytes: Int64
    public var id: URL { url }

    public static func list(in directory: URL) -> [Self] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { url -> Self? in
            guard url.pathExtension == "mp4", let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            let sample = name.hasSuffix("_sample")
            let partial = name.hasSuffix("_partial")
            let parts = name.split(separator: "_")
            let range = parts.dropLast(sample || partial ? 1 : 0).last?.split(separator: "-") ?? []
            func stamp(_ x: Substring) -> String {
                "\(x.prefix(2)):\(x.dropFirst(2).prefix(2)):\(x.suffix(2))"
            }
            let valid = range.count == 2 && range.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isNumber) }
            let suffix = partial ? L(" · Một phần", " · Partial") : (sample ? L(" · Mẫu", " · Sample") : "")
            let title = valid ? range.map(stamp).joined(separator: " – ") + suffix : name
            return Self(url: url, title: title, bytes: Int64(values.fileSize ?? 0))
        }.sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }
}
