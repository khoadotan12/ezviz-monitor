import Foundation

public struct HTTPReply: Sendable {
    public let status: Int
    public var headers: [String: String] = [:]
    public let body: Data

    /// 403 do proxy công ty (Squid…) trả về, không phải do máy chủ EZVIZ.
    var blockedByProxy: Bool {
        status == 407 || status == 403 && (headers["x-squid-error"] != nil || (headers["server"] ?? "").lowercased().hasPrefix("squid"))
    }
}

public struct UploadFile: Sendable { let field: String; let name: String; let data: Data }

public protocol HTTPTransport: Sendable {
    func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data)
    func get(_ url: String) async throws -> HTTPReply
    func upload(_ url: String, form: [String: String], files: [UploadFile]) async throws -> (status: Int, body: Data)
    /// Mở luồng video; trả về khi đã có header. `timeout` là thời gian chờ tối đa giữa hai lần có dữ liệu.
    func stream(_ url: String, timeout: TimeInterval) async throws -> HTTPStream
    /// Có tới được máy chủ không; phản hồi HTTP nào cũng tính là có mạng.
    func reachable(_ url: String) async -> Bool
}

public struct HTTPStream: Sendable {
    let status: Int
    let chunks: AsyncThrowingStream<Data, Error>
    var cancel: @Sendable () -> Void = {}
}

/// Lỗi mạng hoặc HTTP. Không kèm URL vì URL có thể chứa token.
public struct NetworkError: Error, CustomStringConvertible {
    /// `offline`: chính Mac mất mạng, không phải máy chủ từ chối.
    enum Kind: Equatable, Sendable { case offline, timeout, http(Int), other }
    public let description: String
    var kind = Kind.other

    static func from(_ error: Error) -> NetworkError {
        let kind: Kind
        switch (error as? URLError)?.code {
        case .timedOut?: kind = .timeout
        case .notConnectedToInternet?, .cannotFindHost?, .dnsLookupFailed?, .internationalRoamingOff?, .dataNotAllowed?: kind = .offline
        default: kind = .other
        }
        return NetworkError(description: error.localizedDescription, kind: kind)
    }
}

/// Đưa từng khối dữ liệu của một lượt tải ra `AsyncThrowingStream`.
private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: CheckedContinuation<Int, Error>?
    let output: AsyncThrowingStream<Data, Error>.Continuation
    init(output: AsyncThrowingStream<Data, Error>.Continuation) { self.output = output }

    func wait(_ continuation: CheckedContinuation<Int, Error>) { lock.withLock { opened = continuation } }
    private func takeOpened() -> CheckedContinuation<Int, Error>? { lock.withLock { defer { opened = nil }; return opened } }

    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        takeOpened()?.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0)
        completionHandler(.allow)
    }
    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive data: Data) { output.yield(data) }
    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        let failure = error.map(NetworkError.from)
        takeOpened()?.resume(throwing: failure ?? NetworkError(description: "máy chủ không trả lời"))
        output.finish(throwing: failure)
    }
}

/// HTTPS qua URLSession: kho chứng chỉ và proxy của macOS, không lưu cache ra đĩa (100 R4).
public struct SystemHTTP: HTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.urlCache = nil
        config.httpCookieStorage = nil
        // Mặc định 6 kết nối mỗi máy chủ sẽ chặn luồng thứ 7 trong 8 luồng video cùng lúc (005).
        config.httpMaximumConnectionsPerHost = 16
        session = URLSession(configuration: config)
    }

    static func encode(_ form: [String: String]) -> Data {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }
        return Data(form.sorted { $0.key < $1.key }.map { "\(q($0.key))=\(q($0.value))" }.joined(separator: "&").utf8)
    }

    public func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data) {
        let reply = try await send(url, method: "POST", type: "application/x-www-form-urlencoded", body: Self.encode(form))
        return (reply.status, reply.body)
    }

    public func get(_ url: String) async throws -> HTTPReply { try await send(url, method: "GET", type: nil, body: nil, timeout: 60) }

    public func upload(_ url: String, form: [String: String], files: [UploadFile]) async throws -> (status: Int, body: Data) {
        let boundary = "ezviz-" + UUID().uuidString
        let reply = try await send(url, method: "POST", type: "multipart/form-data; boundary=" + boundary,
                                   body: Self.multipart(form, files, boundary: boundary), timeout: 60)
        return (reply.status, reply.body)
    }

    static func multipart(_ form: [String: String], _ files: [UploadFile], boundary: String) -> Data {
        var out = Data()
        func add(_ text: String) { out.append(Data(text.utf8)) }
        for (key, value) in form.sorted(by: { $0.key < $1.key }) {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        for file in files {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(file.field)\"; filename=\"\(file.name)\"\r\n"
                + "Content-Type: application/octet-stream\r\n\r\n")
            out.append(file.data)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        return out
    }

    private func send(_ url: String, method: String, type: String?, body: Data?, timeout: TimeInterval? = nil) async throws -> HTTPReply {
        guard let target = URL(string: url) else { throw NetworkError(description: "địa chỉ EZVIZ không hợp lệ") }
        var request = URLRequest(url: target)
        request.httpMethod = method
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        if let timeout { request.timeoutInterval = timeout }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers["\(k)".lowercased()] = "\(v)" }
            return HTTPReply(status: http?.statusCode ?? 0, headers: headers, body: data)
        } catch {
            throw NetworkError.from(error)
        }
    }

    public func stream(_ url: String, timeout: TimeInterval) async throws -> HTTPStream {
        guard let target = URL(string: url) else { throw NetworkError(description: "địa chỉ EZVIZ không hợp lệ") }
        let (chunks, output) = AsyncThrowingStream<Data, Error>.makeStream()
        let delegate = StreamDelegate(output: output), task = session.dataTask(with: URLRequest(url: target, timeoutInterval: timeout))
        task.delegate = delegate
        output.onTermination = { _ in task.cancel() }
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { opened in
                delegate.wait(opened)
                task.resume()
            }
        } onCancel: { task.cancel() }
        return HTTPStream(status: status, chunks: chunks, cancel: { task.cancel() })
    }

    public func reachable(_ url: String) async -> Bool { (try? await send(url, method: "HEAD", type: nil, body: nil, timeout: 5)) != nil }
}

public struct EzvizToken: Equatable, Sendable {
    let access: String
    let area: String
    let expireMS: Int
}

/// Nơi giữ token giữa các lần chạy. Không có thì token chỉ nằm trong bộ nhớ (100 R5).
protocol TokenStore: AnyObject, Sendable {
    func loadToken() throws -> EzvizToken?
    func saveToken(_ token: EzvizToken) throws
}

public struct Device: Equatable, Sendable {
    public let serial: String
    public let name: String
    public let model: String
    public let online: Bool
    public let encrypted: Bool
}

public struct DeviceStatus: Equatable, Sendable {
    public let diskNum: Int
    public let diskState: String
    public let cloudStatus: Int
}

struct Alarm: Equatable, Sendable {
    let id: String
    let type: Int
    let name: String
    let timeMS: Int
    let encrypted: Bool
    let picURL: String

    var date: Date { Date(timeIntervalSince1970: Double(timeMS) / 1000) }
}

/// Client EZVIZ Open Platform (001 contracts/ezviz-api.md).
public actor EzvizClient {
    private static let log = Log("ezviz.client")
    static let refreshMarginMS = 24 * 3600 * 1000
    static let pageSize = 50

    private let secrets: Secrets
    nonisolated var apiBase: String { secrets.apiBase }
    nonisolated let http: HTTPTransport
    private let nowMS: @Sendable () -> Int
    private let store: TokenStore?
    private var token: EzvizToken?
    private var backoff = 0
    private var blockedUntilMS = 0

    public init(secrets: Secrets, http: HTTPTransport = SystemHTTP(),
                nowMS: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }) {
        self.init(secrets: secrets, http: http, store: nil, nowMS: nowMS)
    }

    init(secrets: Secrets, http: HTTPTransport, store: TokenStore?, nowMS: @escaping @Sendable () -> Int) {
        self.secrets = secrets
        self.http = http
        self.nowMS = nowMS
        self.store = store
        token = try? store?.loadToken()
        Redactor.register(token?.access)
        Redactor.register(secrets.appKey)
        Redactor.register(secrets.appSecret)
    }

    private func send(_ url: String, _ form: [String: String]) async throws -> JSONValue {
        let (status, data) = try await http.post(url, form: form)
        guard (200..<300).contains(status) else { throw NetworkError(description: "HTTP \(status)", kind: .http(status)) }
        guard let body = try? JSONValue.parse(data) else { throw NetworkError(description: "EZVIZ trả về nội dung không phải JSON") }
        let code = body["code"]?.looseString ?? ""
        guard code == "200" else {
            let error = EzvizError.from(code: code, message: body["msg"]?.looseString ?? "")
            if error.kind == .rateLimit {
                backoff = min(15 * 60, max(60, backoff * 2))
                blockedUntilMS = nowMS() + backoff * 1000
                Self.log.warning("EZVIZ giới hạn lượt gọi, tạm dừng \(backoff) giây")
            }
            throw error
        }
        return body
    }

    private func refresh() async throws -> EzvizToken {
        let body = try await send(secrets.apiBase + "/api/lapp/token/get", ["appKey": secrets.appKey, "appSecret": secrets.appSecret])
        let access = body["data"]?["accessToken"]?.looseString ?? ""
        Redactor.register(access)
        var area = body["data"]?["areaDomain"]?.looseString ?? ""
        if area.isEmpty { area = secrets.apiBase }
        while area.hasSuffix("/") { area.removeLast() }
        let expire = body["data"]?["expireTime"]?.looseInt ?? 0
        let fresh = EzvizToken(access: access, area: area, expireMS: expire > 0 ? expire : nowMS() + 7 * 24 * 3600 * 1000)
        token = fresh
        try store?.saveToken(fresh)
        Self.log.info("Đã lấy token EZVIZ mới, vùng \(area)")
        return fresh
    }

    func call(_ path: String, _ params: [String: String] = [:]) async throws -> JSONValue {
        guard nowMS() >= blockedUntilMS else {
            throw EzvizError(.rateLimit, "backoff", "Đang tạm dừng gọi EZVIZ do giới hạn lượt gọi", "Tool sẽ tự thử lại.")
        }
        var current: EzvizToken
        if let token, !token.access.isEmpty, token.expireMS - nowMS() >= Self.refreshMarginMS {
            current = token
        } else {
            current = try await refresh()
        }
        func form(_ t: EzvizToken) -> [String: String] { params.merging(["accessToken": t.access]) { $1 } }
        let body: JSONValue
        do {
            body = try await send(current.area + path, form(current))
        } catch let error as EzvizError where error.kind == .tokenExpired {
            // Lời gọi khác vừa làm mới thì dùng luôn token đó.
            if let token, token.access != current.access { current = token } else { current = try await refresh() }
            body = try await send(current.area + path, form(current))
        }
        backoff = 0
        return body
    }

    private func paged(_ path: String, _ params: [String: String] = [:]) async throws -> [JSONValue] {
        var items: [JSONValue] = []
        for page in 0... {
            let body = try await call(path, params.merging(["pageStart": "\(page)", "pageSize": "\(Self.pageSize)"]) { $1 })
            let data = body["data"]?.array ?? []
            items += data
            let total = body["page"]?["total"]?.looseInt ?? items.count
            if data.isEmpty || items.count >= total || data.count < Self.pageSize { break }
        }
        return items
    }

    public func devices() async throws -> [Device] {
        try await paged("/api/lapp/device/list").map {
            let model = $0["model"]?.looseString ?? ""
            return Device(serial: $0["deviceSerial"]?.looseString ?? "", name: $0["deviceName"]?.looseString ?? "",
                          model: model.isEmpty ? $0["deviceType"]?.looseString ?? "" : model,
                          online: $0["status"]?.looseInt == 1, encrypted: ($0["isEncrypt"]?.looseInt ?? 0) != 0)
        }
    }

    public func status(serial: String, channel: Int = 1) async throws -> DeviceStatus {
        let d = try await call("/api/lapp/device/status/get", ["deviceSerial": serial, "channel": "\(channel)"])["data"]
        return DeviceStatus(diskNum: d?["diskNum"]?.looseInt ?? 0, diskState: d?["diskState"]?.looseString ?? "",
                            cloudStatus: d?["cloudStatus"]?.looseInt ?? -1)
    }

    func alarms(serial: String, fromMS: Int, toMS: Int) async throws -> [Alarm] {
        try await paged("/api/lapp/alarm/device/list", ["deviceSerial": serial, "startTime": "\(fromMS)", "endTime": "\(toMS)",
                                                        "alarmType": "-1", "status": "2"])
            .compactMap { r in
                let id = r["alarmId"]?.looseString ?? ""
                guard !id.isEmpty else { return nil }
                let url = r["alarmPicUrl"]?.looseString ?? ""
                return Alarm(id: id, type: r["alarmType"]?.looseInt ?? 0, name: r["alarmName"]?.looseString ?? "",
                             timeMS: r["alarmTime"]?.looseInt ?? 0,
                             encrypted: r["isEncrypt"]?.looseInt == 1 || url.contains("isEncrypted=1"), picURL: url)
            }
            .sorted { $0.timeMS < $1.timeMS }
    }

    /// Địa chỉ phát lại FLV của một đoạn đã ghi. `source`: 2 là thẻ nhớ, 3 là cloud. Địa chỉ có chữ ký: không ghi log.
    func playbackURL(_ camera: Camera, _ start: Date, _ end: Date, speed: Int, source: Int = 2) async throws -> String {
        func text(_ date: Date) -> String { ShopTime.naive(date).replacingOccurrences(of: "T", with: " ") }
        var params = ["deviceSerial": camera.serial, "channelNo": "\(camera.channel)", "type": "\(source)", "protocol": "4", "quality": "1",
                      "startTime": text(start), "stopTime": text(end), "expireTime": "600", "supportH265": "1"]
        if speed > 1 { params["playbackSpeed"] = "\(speed)" }
        let url = try await call("/api/lapp/v2/live/address/get", params)["data"]?["url"]?.looseString ?? ""
        guard let parts = URLComponents(string: url), parts.scheme == "https", !(parts.host ?? "").isEmpty else {
            throw PlaybackError("EZVIZ không trả về địa chỉ phát lại HTTPS.")
        }
        return url
    }

    /// Chụp một ảnh; trả URL tạm để tải.
    func capture(serial: String, channel: Int) async throws -> String {
        let url = try await call("/api/lapp/device/capture", ["deviceSerial": serial, "channelNo": "\(channel)"])["data"]?["picUrl"]?.looseString ?? ""
        guard !url.isEmpty else { throw EzvizError(.other, "capture", "EZVIZ không trả về ảnh", "Thử lại sau.") }
        return url
    }
}
