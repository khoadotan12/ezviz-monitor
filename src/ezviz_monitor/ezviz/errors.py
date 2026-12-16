"""Mã lỗi EZVIZ → exception kèm thông điệp tiếng Việt và cách sửa (contracts/ezviz-api.md, FR-037)."""

from __future__ import annotations


class EzvizError(Exception):
    """Lỗi chung từ EZVIZ API."""

    def __init__(self, code: str, message: str, hint: str = "") -> None:
        self.code = str(code)
        self.message = message
        self.hint = hint
        super().__init__(f"[{self.code}] {message}" + (f" — {hint}" if hint else ""))


class TokenExpired(EzvizError):
    """10002: token hết hạn, client tự lấy token mới."""


class AuthError(EzvizError):
    """Sai key/secret, appKey bị khoá, sai vùng (mã thoát 3)."""


class RateLimitError(EzvizError):
    """Bị chặn, hết lượt gọi, gọi quá nhanh, vượt băng thông: backoff tới 15 phút."""


class CameraOffline(EzvizError):
    """20007."""


class CaptureTooFast(EzvizError):
    """20008: chụp quá nhanh, đợi ≥ 4 giây."""


class CaptureFailed(EzvizError):
    """60017."""


class PermissionDenied(EzvizError):
    """10051."""


_AUTH_HINT = "Kiểm tra EZVIZ_APP_KEY và EZVIZ_APP_SECRET trong .env (xem docs/huong-dan-thiet-lap.md, bước 2)."

_TABLE: dict[str, tuple[type[EzvizError], str, str]] = {
    "10002": (TokenExpired, "Token truy cập đã hết hạn", "Tool sẽ tự lấy token mới."),
    "10001": (AuthError, "Tham số gửi lên EZVIZ không hợp lệ", _AUTH_HINT),
    "10017": (AuthError, "appKey không tồn tại", _AUTH_HINT + " Có thể bạn đăng ký ở sai khu vực tài khoản."),
    "10030": (AuthError, "appKey và appSecret không khớp nhau", _AUTH_HINT),
    "10005": (AuthError, "appKey đã bị khoá", "Đăng nhập trang developer EZVIZ để kiểm tra trạng thái application."),
    "10006": (RateLimitError, "IP bị EZVIZ chặn tạm thời", "Tool sẽ tạm dừng gọi API rồi thử lại."),
    "10007": (RateLimitError, "Đã hết lượt gọi API trong hôm nay", "Tool sẽ tạm dừng gọi API rồi thử lại."),
    "10029": (RateLimitError, "Gọi API quá nhanh", "Tool sẽ tạm dừng gọi API rồi thử lại."),
    "60048": (RateLimitError, "Vượt giới hạn băng thông của gói developer", "Tool sẽ tạm dừng rồi thử lại."),
    "20007": (CameraOffline, "Camera đang offline", "Kiểm tra nguồn điện và Wi-Fi của camera."),
    "20008": (CaptureTooFast, "Chụp ảnh quá nhanh", "Đợi ít nhất 4 giây giữa hai lần chụp."),
    "60017": (CaptureFailed, "Camera chụp ảnh thất bại", "Sẽ thử lại ở lượt sau."),
    "10051": (
        PermissionDenied,
        "Tài khoản developer không có quyền với camera này",
        "Kiểm tra camera đã nằm trong đúng tài khoản EZVIZ đã đăng ký developer chưa.",
    ),
}


def error_for(code: str | int, msg: str = "") -> EzvizError:
    code = str(code)
    if code in _TABLE:
        cls, message, hint = _TABLE[code]
        return cls(code, message, hint)
    return EzvizError(code, msg or "Lỗi không rõ từ EZVIZ", "Xem log để biết chi tiết; tool sẽ thử lại theo lịch.")
