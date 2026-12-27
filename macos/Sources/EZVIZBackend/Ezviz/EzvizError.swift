import Foundation

/// Lỗi EZVIZ kèm câu tiếng Việt và cách sửa; cùng nội dung với `ezviz/errors.py`.
public struct EzvizError: Error, Equatable, CustomStringConvertible {
    public enum Kind: Sendable { case tokenExpired, auth, rateLimit, offline, tooFast, captureFailed, denied, other }
    public let kind: Kind
    public let code: String
    public let message: String
    public let hint: String
    public var description: String { "[\(code)] \(message)" + (hint.isEmpty ? "" : " — \(hint)") }

    public init(_ kind: Kind, _ code: String, _ message: String, _ hint: String = "") {
        self.kind = kind
        self.code = code
        self.message = message
        self.hint = hint
    }

    private static let authHint = "Kiểm tra EZVIZ_APP_KEY và EZVIZ_APP_SECRET trong .env (xem docs/huong-dan-thiet-lap.md, bước 2)."
    private static let pause = "Tool sẽ tạm dừng gọi API rồi thử lại."

    public static func from(code: String, message: String) -> EzvizError {
        func e(_ kind: Kind, _ text: String, _ hint: String) -> EzvizError { EzvizError(kind, code, text, hint) }
        switch code {
        case "10002": return e(.tokenExpired, "Token truy cập đã hết hạn", "Tool sẽ tự lấy token mới.")
        case "10001": return e(.auth, "Tham số gửi lên EZVIZ không hợp lệ", authHint)
        case "10017": return e(.auth, "appKey không tồn tại", authHint + " Có thể bạn đăng ký ở sai khu vực tài khoản.")
        case "10030": return e(.auth, "appKey và appSecret không khớp nhau", authHint)
        case "10005": return e(.auth, "appKey đã bị khoá", "Đăng nhập trang developer EZVIZ để kiểm tra trạng thái application.")
        case "10006": return e(.rateLimit, "IP bị EZVIZ chặn tạm thời", pause)
        case "10007": return e(.rateLimit, "Đã hết lượt gọi API trong hôm nay", pause)
        case "10029": return e(.rateLimit, "Gọi API quá nhanh", pause)
        case "60048": return e(.rateLimit, "Vượt giới hạn băng thông của gói developer", "Tool sẽ tạm dừng rồi thử lại.")
        case "20007": return e(.offline, "Camera đang offline", "Kiểm tra nguồn điện và Wi-Fi của camera.")
        case "20008": return e(.tooFast, "Chụp ảnh quá nhanh", "Đợi ít nhất 4 giây giữa hai lần chụp.")
        case "60017": return e(.captureFailed, "Camera chụp ảnh thất bại", "Sẽ thử lại ở lượt sau.")
        case "10051": return e(.denied, "Tài khoản developer không có quyền với camera này",
                               "Kiểm tra camera đã nằm trong đúng tài khoản EZVIZ đã đăng ký developer chưa.")
        default: return e(.other, message.isEmpty ? "Lỗi không rõ từ EZVIZ" : message,
                          "Xem log để biết chi tiết; tool sẽ thử lại theo lịch.")
        }
    }
}
