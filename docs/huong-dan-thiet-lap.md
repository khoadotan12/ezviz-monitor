# Hướng dẫn thiết lập EZVIZ Monitor

Làm lần lượt từ bước 1 đến bước 7. Mất khoảng 30 phút. Mọi lệnh chạy trong thư mục dự án `~/Documents/Other/ezviz-monitor`.

> **Bảo mật**: appKey, appSecret, mã xác minh camera và token Telegram chỉ nằm trong file `.env`. Không dán các giá trị này vào chat, email hay ảnh chụp màn hình. File `.env` đã được git bỏ qua.

## Bước 1. Đăng ký EZVIZ Open Platform

1. Mở trang developer quốc tế của EZVIZ (Open Platform), bấm đăng nhập.
2. Đăng nhập bằng **chính tài khoản app EZVIZ đang có camera** (tài khoản bạn dùng trên điện thoại).
3. Chọn đúng **khu vực** (region) của tài khoản, giống với khu vực bạn chọn khi đăng ký app EZVIZ.
   - Sai khu vực thì vẫn lấy được token nhưng tool sẽ báo "không thấy camera nào".
4. Xem giới hạn của gói developer miễn phí trên trang tài khoản (thời hạn, số thiết bị, băng thông) và ghi lại.

## Bước 2. Tạo application, lấy appKey/appSecret

1. Trong trang developer, vào mục **Application** → tạo application mới (tên tuỳ ý, ví dụ `ezviz-monitor`).
2. Mở application vừa tạo, sao chép **AppKey** và **AppSecret**.
3. Trong Terminal:

   ```bash
   cp .env.example .env
   open -e .env
   ```

4. Dán vào hai dòng `EZVIZ_APP_KEY=` và `EZVIZ_APP_SECRET=`, lưu file.

## Bước 3. Tạo bot Telegram

1. Mở Telegram, tìm **@BotFather**, gửi `/newbot`, đặt tên cho bot.
2. BotFather gửi lại một token dạng `123456:ABC…`. Dán vào dòng `TELEGRAM_BOT_TOKEN=` trong `.env`.
3. Để trống `TELEGRAM_CHAT_ID`. Mở bot vừa tạo và gửi `/start`: lệnh `setup` sẽ tự lấy chat ID.

## Bước 4. Tắt mã hoá video

Tool **không giải mã** ảnh hay video, nên camera được theo dõi phải tắt mã hoá. Có hai cách:

- **Trong app EZVIZ**: chọn camera → ⚙ Cài đặt → **Mã hoá video** (Image/Video Encryption) → tắt.
- **Để `setup` tắt giúp**: khi được hỏi, nhập mã xác minh 6 chữ IN HOA dán dưới đáy camera. Có thể ghi sẵn vào `.env` dạng `EZVIZ_VALIDATE_CODE_<TÊN NGẮN>=ABCDEF` (tắt xong có thể xoá dòng này).

## Bước 5. Chạy thiết lập

```bash
uv sync
uv run ezviz-monitor setup
```

Lệnh này lần lượt:

1. Kiểm tra appKey/appSecret và lấy token.
2. Liệt kê **toàn bộ** camera trong tài khoản. Bạn chọn camera cần theo dõi bằng số thứ tự (ví dụ `1,2`) hoặc gõ serial.
3. Đặt tên ngắn cho từng camera (gợi ý sẵn theo tên trong app, bỏ dấu), chọn **đúng 1 camera hướng ra cửa** để đếm khách, và mô tả vị trí cửa.
4. Kiểm tra mã hoá video (bước 4).
5. Lấy chat ID Telegram và gửi tin thử.
6. Bật tự chạy khi đăng nhập Mac.

Chạy lại `setup` bất cứ lúc nào để sửa cấu hình; dữ liệu cũ trong `data/` giữ nguyên. Sửa riêng một phần: `uv run ezviz-monitor setup --section cameras` (hoặc `ezviz`, `telegram`, `autostart`).

## Bước 6. Cấp quyền ghi cho tiến trình nền

Bước tự chạy cũng tạo app `~/Applications/EZVIZ Monitor.app` mang icon của tool (`assets/EZVIZ-Monitor.icns`). Nhờ đó mục **System Settings → General → Login Items** hiện "EZVIZ Monitor" kèm icon thay vì "python3.11". Mở app này thì Finder mở thư mục `data/`.

Thư mục dự án nằm trong `~/Documents`. macOS có thể chặn tiến trình nền ghi vào đây. Bước tự chạy của `setup` (hoặc lệnh `install`) chờ tối đa 90 giây để kiểm tra:

- Nếu báo **thiếu quyền**: mở **System Settings → Privacy & Security → Full Disk Access**, bấm **+**, nhấn `Cmd+Shift+G` và dán đường dẫn python mà lệnh in ra, bật công tắc, rồi chạy:

  ```bash
  uv run ezviz-monitor restart
  ```

- Nếu báo lỗi khác: đọc dòng lỗi được in ra và log ở `~/Library/Logs/ezviz-monitor/`.

## Bước 7. Kiểm tra

```bash
uv run ezviz-monitor status
uv run ezviz-monitor test-notify
```

Các lệnh tra cứu dùng cho bước kiểm chứng (Spike S0):

| Lệnh | Để làm gì |
|------|-----------|
| `uv run ezviz-monitor cameras` | Xem toàn bộ camera trong tài khoản |
| `uv run ezviz-monitor alarms --camera C6N --since 2h --raw` | Xem sự kiện thô, tìm mã "phát hiện người" |
| `uv run ezviz-monitor probe-capture --camera C6N` | Chụp thử 1 ảnh |
| `uv run ezviz-monitor probe-playback --camera C6N --minutes 1` | Thử ghi video phát lại từ thẻ nhớ |

## Sửa cấu hình bằng tay

`config.toml` có chú thích tiếng Việt cho từng mục (giờ mở cửa, chu kỳ chụp, loại sự kiện bất thường…). Sửa xong thì chạy:

```bash
uv run ezviz-monitor restart
```

## Lỗi thường gặp

| Thông báo | Cách sửa |
|-----------|----------|
| `appKey và appSecret không khớp nhau` | Sao chép lại cả hai giá trị ở bước 2, chú ý không thừa khoảng trắng |
| `appKey không tồn tại` | Kiểm tra lại appKey; có thể bạn đăng ký ở sai khu vực (bước 1) |
| `appKey đã bị khoá` | Đăng nhập trang developer để xem trạng thái application |
| `Tài khoản developer không thấy camera nào` | Đăng ký developer bằng đúng tài khoản app EZVIZ có camera, đúng khu vực (bước 1) |
| `… đang bật mã hoá video` | Làm bước 4 |
| `TELEGRAM_BOT_TOKEN sai` | Lấy lại token với @BotFather (bước 3) |
| `TELEGRAM_CHAT_ID sai hoặc bạn chưa nhắn /start` | Nhắn `/start` cho bot rồi chạy `uv run ezviz-monitor setup --section telegram` |
| `macOS chặn tiến trình nền ghi vào thư mục Documents` | Làm bước 6 |
| `proxy của mạng đang dùng chặn máy chủ ảnh EZVIZ …` | Mở app từ Dock hoặc Finder, không mở bằng lệnh `open` từ terminal có đặt `HTTPS_PROXY`; hoặc đổi sang wifi nhà, 4G |
| `probe-playback` báo luồng dừng sớm (chỉ vài giây) | Phát lại thẻ nhớ qua cloud chưa dùng được từ mạng này. Giữ `clips.enabled = false`; thử lại ở mạng khác |
| Tin tổng kết có dòng "dùng ảnh sự kiện thay thế" | Clip đang tắt hoặc không lấy được video. Dữ liệu ngày đó vẫn có ảnh sự kiện và ảnh định kỳ; ChatGPT đọc `coverage` để biết |
| `💾 …: thẻ nhớ lỗi (chưa format)` | Format thẻ trong app EZVIZ (mất video cũ trên thẻ) hoặc thay thẻ mới |

## Gỡ tự chạy

```bash
uv run ezviz-monitor uninstall
```

Lệnh này chỉ gỡ LaunchAgent; `data/`, `config.toml` và `.env` vẫn giữ nguyên.
