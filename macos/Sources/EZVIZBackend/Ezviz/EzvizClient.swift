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
}

/// Lỗi mạng hoặc HTTP. Không kèm URL vì URL có thể chứa token.
public struct NetworkError: Error, CustomStringConvertible {
    public let description: String
}

/// HTTPS qua URLSession: kho chứng chỉ và proxy của macOS, không lưu cache ra đĩa (100 R4).
public struct SystemHTTP: HTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.urlCache = nil
        config.httpCookieStorage = nil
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
            throw NetworkError(description: error.localizedDescription)
        }
    }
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
    private let http: HTTPTransport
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
        guard (200..<300).contains(status) else { throw NetworkError(description: "HTTP \(status)") }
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

    /// Chụp một ảnh; trả URL tạm để tải.
    func capture(serial: String, channel: Int) async throws -> String {
        let url = try await call("/api/lapp/device/capture", ["deviceSerial": serial, "channelNo": "\(channel)"])["data"]?["picUrl"]?.looseString ?? ""
        guard !url.isEmpty else { throw EzvizError(.other, "capture", "EZVIZ không trả về ảnh", "Thử lại sau.") }
        return url
    }
}
