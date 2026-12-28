import Foundation

/// Lỗi khi gọi Telegram. Không bao giờ kèm URL vì URL chứa token bot.
struct TelegramError: Error, CustomStringConvertible { let description: String }

struct Telegram {
    static let api = "https://api.telegram.org"
    private let token: String
    let chat: String
    private let http: HTTPTransport

    init(token: String, chat: String, http: HTTPTransport) {
        Redactor.register(token)
        Redactor.register(chat)
        self.token = token
        self.chat = chat
        self.http = http
    }

    @discardableResult
    private func call(_ method: String, _ form: [String: String], files: [UploadFile] = []) async throws -> JSONValue {
        let url = "\(Self.api)/bot\(token)/\(method)"
        let status: Int, data: Data
        do {
            (status, data) = files.isEmpty ? try await http.post(url, form: form) : try await http.upload(url, form: form, files: files)
        } catch {
            throw TelegramError(description: "Lỗi mạng khi gọi Telegram (\(error))")
        }
        let body = (try? JSONValue.parse(data)) ?? .null
        switch status {
        case 401: throw TelegramError(description: "TELEGRAM_BOT_TOKEN sai hoặc bot đã bị xoá. Tạo lại token với @BotFather.")
        case 400, 403:
            let why = body["description"]?.string ?? ""
            if status == 403 || why.lowercased().contains("chat not found") {
                throw TelegramError(description: "TELEGRAM_CHAT_ID sai hoặc bạn chưa nhắn /start cho bot. Nhắn /start rồi chạy lại setup.")
            }
            throw TelegramError(description: "Telegram từ chối yêu cầu: \(why.isEmpty ? "Bad Request" : why)")
        case 200 where body["ok"] == .bool(true): return body["result"] ?? .null
        default: throw TelegramError(description: "Telegram trả lỗi HTTP \(status)")
        }
    }

    func send(_ text: String, photos: [String] = []) async throws {
        let files = photos.prefix(10).compactMap { path in
            FileManager.default.contents(atPath: path).map { ((path as NSString).lastPathComponent, $0) }
        }
        let caption = String(text.prefix(1024))
        switch files.count {
        case 0: try await call("sendMessage", ["chat_id": chat, "text": text])
        case 1: try await call("sendPhoto", ["chat_id": chat, "caption": caption], files: [UploadFile(field: "photo", name: files[0].0, data: files[0].1)])
        default:
            let media = files.indices.map { i -> JSONValue in
                var item: Record = ["type": .string("photo"), "media": .string("attach://photo\(i)")]
                if i == 0, !caption.isEmpty { item["caption"] = .string(caption) }
                return .object(item)
            }
            try await call("sendMediaGroup", ["chat_id": chat, "media": JSONLine.encode(.array(media))],
                           files: files.enumerated().map { UploadFile(field: "photo\($0)", name: $1.0, data: $1.1) })
        }
    }

    /// Chat ID của tin nhắn gần nhất gửi cho bot.
    func latestChat() async throws -> String? {
        for update in try await call("getUpdates", ["timeout": "0"]).array?.reversed() ?? [] {
            if let id = (update["message"] ?? update["my_chat_member"])?["chat"]?["id"], id != .null { return id.looseString }
        }
        return nil
    }
}
