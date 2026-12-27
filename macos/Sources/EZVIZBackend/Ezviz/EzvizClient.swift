import Foundation

public protocol HTTPTransport: Sendable {
    func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data)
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
        guard let target = URL(string: url) else { throw NetworkError(description: "địa chỉ EZVIZ không hợp lệ") }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.encode(form)
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw NetworkError(description: error.localizedDescription)
        }
    }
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

/// Client EZVIZ Open Platform (001 contracts/ezviz-api.md). Bước 1 chỉ có các lệnh đọc; token giữ trong bộ nhớ (100 R5).
public actor EzvizClient {
    struct Token { let access: String; let area: String; let expireMS: Int }
    static let refreshMarginMS = 24 * 3600 * 1000
    static let pageSize = 50

    private let secrets: Secrets
    private let http: HTTPTransport
    private let nowMS: @Sendable () -> Int
    private var token: Token?
    private var backoff = 0
    private var blockedUntilMS = 0

    public init(secrets: Secrets, http: HTTPTransport = SystemHTTP(),
                nowMS: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }) {
        self.secrets = secrets
        self.http = http
        self.nowMS = nowMS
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
            }
            throw error
        }
        return body
    }

    private func refresh() async throws -> Token {
        let body = try await send(secrets.apiBase + "/api/lapp/token/get", ["appKey": secrets.appKey, "appSecret": secrets.appSecret])
        let access = body["data"]?["accessToken"]?.looseString ?? ""
        Redactor.register(access)
        var area = body["data"]?["areaDomain"]?.looseString ?? ""
        if area.isEmpty { area = secrets.apiBase }
        while area.hasSuffix("/") { area.removeLast() }
        let expire = body["data"]?["expireTime"]?.looseInt ?? 0
        let fresh = Token(access: access, area: area, expireMS: expire > 0 ? expire : nowMS() + 7 * 24 * 3600 * 1000)
        token = fresh
        return fresh
    }

    func call(_ path: String, _ params: [String: String] = [:]) async throws -> JSONValue {
        guard nowMS() >= blockedUntilMS else {
            throw EzvizError(.rateLimit, "backoff", "Đang tạm dừng gọi EZVIZ do giới hạn lượt gọi", "Tool sẽ tự thử lại.")
        }
        var current: Token
        if let token, !token.access.isEmpty, token.expireMS - nowMS() >= Self.refreshMarginMS {
            current = token
        } else {
            current = try await refresh()
        }
        func form(_ t: Token) -> [String: String] { params.merging(["accessToken": t.access]) { $1 } }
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
}
