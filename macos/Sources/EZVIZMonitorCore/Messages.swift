import Foundation

/// Message JSON Lines từ `ezviz-monitor serve` (contracts/ipc.md).
public enum BackendMessage: Equatable, Sendable {
    case hello(version: String, pid: Int)
    case state(MonitorState)
    case playback(PlaybackProgress)
    case activity(ActivityEntry)
    case result(id: String, ok: Bool, error: String?, image: String?)
    case playbackSaved(camera: String, date: String)
    case fatal(code: String, message: String)
    case stopped
    case unknown(String)

    private struct Envelope: Decodable { let type: String }
    private struct Hello: Decodable { let version: String; let pid: Int }
    private struct Fatal: Decodable { let code: String; let message: String }
    private struct Saved: Decodable { let camera: String; let date: String }
    private struct ResultData: Decodable { let image: String? }
    private struct Result: Decodable { let id: String; let ok: Bool; let error: String?; let data: ResultData? }

    public static func decode(_ line: Data) throws -> BackendMessage {
        let d = JSONCoding.decoder()
        let type = try d.decode(Envelope.self, from: line).type
        switch type {
        case "hello":
            let h = try d.decode(Hello.self, from: line)
            return .hello(version: h.version, pid: h.pid)
        case "state":
            return .state(try d.decode(MonitorState.self, from: line))
        case "playback":
            return .playback(try d.decode(PlaybackProgress.self, from: line))
        case "activity":
            return .activity(try d.decode(ActivityEntry.self, from: line))
        case "result":
            let r = try d.decode(Result.self, from: line)
            return .result(id: r.id, ok: r.ok, error: r.error, image: r.data?.image)
        case "fatal":
            let f = try d.decode(Fatal.self, from: line)
            return .fatal(code: f.code, message: f.message)
        case "stopped":
            return .stopped
        case "playback_saved":
            let s = try d.decode(Saved.self, from: line)
            return .playbackSaved(camera: s.camera, date: s.date)
        default:
            return .unknown(type)
        }
    }
}

/// Lệnh gửi xuống backend: một object JSON trên một dòng.
public enum BackendCommand: Sendable {
    case captureNow(camera: String, id: String)
    /// Trả lời đề nghị dọn dữ liệu cũ: `confirm` = xoá, không thì giữ nguyên.
    case cleanup(prompt: String, confirm: Bool, id: String)
    /// Đặt (`closed` = true) hoặc bỏ ngày quán nghỉ, các ngày dạng YYYY-MM-DD.
    case closedDays(days: [String], closed: Bool, id: String)
    case refresh
    case shutdown

    public func line() -> Data {
        var obj: [String: Any]
        switch self {
        case let .captureNow(camera, id): obj = ["cmd": "capture_now", "camera": camera, "id": id]
        case let .cleanup(prompt, confirm, id): obj = ["cmd": "cleanup", "prompt": prompt, "confirm": confirm, "id": id]
        case let .closedDays(days, closed, id): obj = ["cmd": "closed_days", "days": days, "closed": closed, "id": id]
        case .refresh: obj = ["cmd": "refresh"]
        case .shutdown: obj = ["cmd": "shutdown"]
        }
        var data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }
}

/// Ghép các mảnh dữ liệu đọc từ pipe thành từng dòng hoàn chỉnh.
public struct LineBuffer: Sendable {
    private var pending = Data()
    public init() {}

    public mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<nl]
            if !line.isEmpty { lines.append(Data(line)) }
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }
}
