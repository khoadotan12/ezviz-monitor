# Contract: `.env` và `config.toml`

Ý nghĩa và ràng buộc của từng trường xem ở [data-model.md §1–2](../data-model.md).

## `.env.example` (FR-034)

```dotenv
# ===== EZVIZ Open Platform =====
# Lấy ở trang developer EZVIZ → Application (xem docs/huong-dan-thiet-lap.md, bước 2)
EZVIZ_APP_KEY=
EZVIZ_APP_SECRET=
# Không cần sửa. Tool tự chuyển sang đúng vùng (areaDomain) sau khi lấy token
# EZVIZ_API_BASE=https://open.ezvizlife.com

# Mã xác minh 6 chữ IN HOA dán dưới đáy camera.
# Chỉ dùng để `setup` tắt "mã hoá video" giúp bạn; tắt xong có thể xoá. Tên biến theo tên ngắn của camera.
# EZVIZ_VALIDATE_CODE_C6N=
# EZVIZ_VALIDATE_CODE_H3C=

# ===== Telegram =====
# Tạo bot với @BotFather → dán token. Chat ID: để trống, `setup` sẽ tự lấy.
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
```

## `config.example.toml` (FR-036)

```toml
# Thư mục dữ liệu đưa cho ChatGPT. Tương đối với thư mục dự án.
data_dir = "data"
retention_days = 30

[schedule]
open_start = "06:00"          # giờ mở cửa = khung đếm khách
open_end = "12:00"
daily_job_delay_minutes = 15  # chờ sau open_end rồi mới cắt clip và gửi tổng kết
alarm_poll_seconds = 60
status_poll_seconds = 120
sd_check_hours = 6
snapshot_minutes = 15         # chỉ trong giờ mở cửa
door_snapshot_seconds = 60    # camera cửa; 0 = tắt; tối thiểu 30

[abnormal]                    # ngoài giờ mở cửa
alarm_types = "all"           # hoặc danh sách mã, vd [10002, 10014]
notify_group_seconds = 60

[customer]
person_alarm_types = "all"    # Spike S0-2 sẽ điền mã "phát hiện người"

[clips]                       # thử nghiệm
enabled = false               # bật sau khi `probe-playback` đạt
pre_seconds = 5
post_seconds = 10
merge_gap_seconds = 10
max_seconds = 60
max_concurrent = 2            # S0-4 thử 2 luồng; không được thì đặt 1
height = 720
fps = 10
keep_source = false

[disk]
min_free_gb = 5

[[cameras]]
name = "C6N"
serial = "XXXXXXXXX"
channel = 1
door = true
door_description = "Cửa chính, camera nhìn từ trong ra ngoài"

[[cameras]]
name = "H3C"
serial = "YYYYYYYYY"
```

## `.gitignore` (FR-023)

```
.env
config.toml
data/
.venv/
```
