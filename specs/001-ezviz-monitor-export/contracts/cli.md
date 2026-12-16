# Contract: CLI `ezviz-monitor`

Chạy bằng `uv run ezviz-monitor <lệnh>` trong thư mục dự án. Mọi thông điệp in ra cho người dùng đều bằng tiếng Việt và **không in secret**. Giá trị secret nếu cần hiện thì chỉ hiện dạng `****abcd`.

## Mã thoát

| Mã | Ý nghĩa |
|----|---------|
| 0 | Thành công |
| 1 | Lỗi chung hoặc lỗi mạng |
| 2 | Cấu hình thiếu hoặc sai (`.env`, `config.toml`) |
| 3 | Lỗi xác thực EZVIZ: sai key/secret, appKey bị khoá, sai vùng |
| 4 | Đã có một tiến trình `run` khác đang chạy |
| 5 | Kiểm tra không đạt (`probe-*`) |

## Lệnh

### Thiết lập & vận hành

| Lệnh | Mô tả | Liên quan |
|------|-------|-----------|
| `setup [--section ezviz\|cameras\|telegram\|autostart]` | Thiết lập tương tác từng bước. Chạy lại để sửa một phần, không đụng dữ liệu | US1, FR-035 |
| `run` | Chạy tiến trình giám sát ở foreground. LaunchAgent gọi lệnh này | FR-001..004 |
| `status [--json]` | Trạng thái tiến trình, camera (online, thẻ nhớ), lần poll cuối, số tin Telegram chờ gửi, số liệu hôm nay, tiến độ clip | FR-005, US5 |
| `start` / `stop` / `restart` | Bật hoặc tắt agent nền (`launchctl bootstrap\|bootout\|kickstart`) | FR-005 |
| `install` | Tạo LaunchAgent, khởi động, chờ heartbeat tối đa 90 giây để kiểm tra quyền ghi vào `data/` (TCC). Không thấy heartbeat thì đọc log: thiếu quyền thì hướng dẫn cấp quyền, lỗi khác thì in lỗi đó | FR-001, R9 |
| `uninstall` | Gỡ LaunchAgent. **Không** xoá `data/`, `config.toml`, `.env` | FR-038 |

### Tra cứu & kiểm chứng (Spike S0)

| Lệnh | Mô tả | Kết quả |
|------|-------|---------|
| `cameras` | Liệt kê **toàn bộ** camera trong tài khoản: STT, tên, serial, model, online, mã hoá, đang theo dõi hay không | S0-1 |
| `alarms --camera NAME [--since 2h] [--raw]` | In sự kiện từ cloud. `--raw` in JSON gốc, đã che URL có token | S0-2, S0-3 |
| `probe-capture --camera NAME` | Chụp 1 ảnh, lưu vào thư mục tạm, in đường dẫn | S0-5 |
| `probe-playback --camera NAME [--minutes 1] [--at "YYYY-MM-DD HH:MM"] [--concurrent 2]` | Lấy URL phát lại thẻ nhớ (HLS rồi FLV; thử thêm nguồn cloud nếu camera có gói lưu trữ cloud), ghi bằng ffmpeg, in kết quả: protocol nào chạy, thời lượng thực, tốc độ tải, thời gian chờ trước khi có hình. `--concurrent 2` thử 2 luồng cùng lúc | S0-4; đạt thì gợi ý `clips.enabled = true` và `clips.max_concurrent` |
| `test-notify` | Gửi 1 thông báo thử qua macOS và Telegram, báo ngay Telegram gửi được hay lỗi gì (không qua hàng đợi) | FR-016 |

### Dữ liệu

| Lệnh | Mô tả |
|------|-------|
| `clips [--date YYYY-MM-DD] [--camera NAME]` | Chạy lại việc cắt clip của một ngày. Chỉ cắt phần chưa có clip, không tạo clip chồng nhau (data-model §6); đặt lại số lần thử; ghi thêm bản `coverage` mới cùng `id` (dòng cuối có hiệu lực). Không gửi lại tin tổng kết |
| `cleanup [--dry-run]` | Dọn dữ liệu quá `retention_days` (FR-020) |
| `validate-data` | Kiểm tra `events.jsonl` theo schema, file tồn tại, mỗi file có đúng 1 dòng trỏ tới (SC-004) |

## Ví dụ: `setup` (rút gọn)

```
$ uv run ezviz-monitor setup
[1/6] Tài khoản EZVIZ
  ✔ Đã đọc EZVIZ_APP_KEY (****9f3a) và EZVIZ_APP_SECRET từ .env
  ✔ Lấy token thành công · vùng: isgpopen.ezvizlife.com

[2/6] Chọn camera cần theo dõi — tài khoản có 8 camera:
   #  Tên trong app     Serial       Model   Online  Mã hoá
   1  Kho               BA1234567    C6N     ✔       —
   2  Quầy thu ngân     BB2345678    H3C     ✔       có
   ...
  Nhập số thứ tự (vd 1,2) hoặc serial, cách nhau bằng dấu phẩy: 1,2
  Tên ngắn cho "Kho" [Kho]: C6N
  Tên ngắn cho "Quầy thu ngân" [Quay_thu_ngan]: H3C
  Camera nào hướng ra cửa (đếm khách)? [C6N]: C6N
  Mô tả vị trí cửa: Cửa chính, camera nhìn từ trong ra ngoài

[3/6] Mã hoá video
  ⚠ H3C đang bật mã hoá video. Tắt ngay bằng mã xác minh (6 chữ in hoa dưới đáy camera)? [y/N]
...
[6/6] Tự chạy khi đăng nhập Mac
  ✔ Đã cài LaunchAgent · tiến trình đang chạy · ghi được vào data/
Sẵn sàng. Camera: C6N (cửa), H3C · Giờ mở cửa 06:00–12:00 · Thông báo: macOS + Telegram
```

## Ví dụ: `status`

```
$ uv run ezviz-monitor status
Tiến trình: đang chạy (pid 4821) · chế độ: NGOÀI GIỜ · poll cuối 14:32:10
Camera   Online   Thẻ nhớ    Lần cuối online
C6N      ✔        bình thường  —
H3C      ✘        bình thường  14:20:03   ← đã báo offline lúc 14:25
Hôm nay: 42 sự kiện · 38 lượt có người (giờ mở cửa) · 31 clip (xong 31/31) · 2 bất thường
Telegram: 0 tin chờ gửi · Dung lượng trống: 182 GB
```
