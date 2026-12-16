# Quickstart & kiểm chứng: EZVIZ Monitor

Hướng dẫn chạy và các kịch bản chứng minh tính năng hoạt động từ đầu đến cuối. Lệnh và mã thoát xem ở [contracts/cli.md](contracts/cli.md). Định dạng dữ liệu xem ở [contracts/data-folder.md](contracts/data-folder.md).

## Điều kiện trước

- macOS, đã có `uv` và `ffmpeg` (`brew install ffmpeg`).
- Tài khoản EZVIZ Open Platform với appKey/appSecret ([docs/huong-dan-thiet-lap.md](../../docs/huong-dan-thiet-lap.md)).
- Bot Telegram: tạo bằng @BotFather, rồi nhắn `/start` cho bot.
- Trên máy dùng mạng công ty có kiểm tra TLS, `uv` cần thêm `--system-certs` (hoặc đặt `UV_NATIVE_TLS=1`).

## Cài đặt

```bash
cd ~/Documents/Other/ezviz-monitor
```

```bash
uv sync --system-certs
```

```bash
cp .env.example .env && cp config.example.toml config.toml
```

Điền `EZVIZ_APP_KEY`, `EZVIZ_APP_SECRET`, `TELEGRAM_BOT_TOKEN` vào `.env`, rồi chạy:

```bash
uv run ezviz-monitor setup
```

## Kiểm thử tự động (không cần camera)

```bash
uv run pytest
```

Kỳ vọng: tất cả test unit, contract và integration đều đạt. Bộ test gồm:
- test quét secret (SC-007);
- test schema `events.jsonl` (SC-004);
- test thuật toán cửa sổ clip: mọi sự kiện nằm trong ít nhất một clip, mỗi clip ≤ 60 giây (SC-010);
- test khởi động lại 10 lần không lưu trùng (SC-003).

## Spike S0: chạy với token thật TRƯỚC khi hoàn thiện clip

| Bước | Lệnh | Đạt khi |
|------|------|---------|
| S0-1 | `uv run ezviz-monitor cameras` | Thấy đủ camera của tài khoản, có vùng `areaDomain` |
| S0-2/3 | Đi qua trước camera cửa, đợi 1 phút, rồi chạy `uv run ezviz-monitor alarms --camera C6N --since 10m --raw` | Có sự kiện, biết `alarmType` của "phát hiện người", và ảnh mở được |
| S0-5 | `uv run ezviz-monitor probe-capture --camera C6N` | Có file JPG mở được |
| S0-4 | `uv run ezviz-monitor probe-playback --camera C6N --minutes 1`, rồi chạy lại với `--concurrent 2` | Có MP4 dài khoảng 60 giây, xem được; biết thời gian chờ mỗi clip và 2 luồng cùng lúc có chạy được không |

Kết quả S0-2 điền vào `customer.person_alarm_types`, cả trong `config.toml` đang dùng lẫn `config.example.toml` (mặc định cho lần cài sau). Nếu S0-4 đạt thì đặt `clips.enabled = true` ở cả hai file, nếu không thì giữ `false` và báo người dùng (research R7). Nếu 2 luồng cùng lúc không chạy được thì đặt `clips.max_concurrent = 1` và ghi số clip tối đa xử lý được trong 30 phút (SC-010).

## Kịch bản kiểm chứng theo user story

### US1: Thiết lập lần đầu
1. Chạy `setup` trên máy chưa cấu hình. Chọn camera bằng số thứ tự, sau đó chạy lại và chọn bằng cách nhập serial.
2. Nhập 1 serial không có trong tài khoản. Kỳ vọng: báo lỗi, không lưu.
3. Sửa `EZVIZ_APP_SECRET` thành sai rồi chạy `setup`. Kỳ vọng: thông báo "appKey/appSecret không khớp", mã thoát 3, không in secret.
4. Bước Telegram: điện thoại nhận được tin thử.
5. Đăng xuất rồi đăng nhập lại Mac, chạy `uv run ezviz-monitor status`. Kỳ vọng: tiến trình đang chạy (SC-008).
6. Với camera đang bật mã hoá video: `setup` cảnh báo ảnh và clip sẽ không dùng được, và đề nghị tắt giúp bằng mã xác minh.
7. Chạy `uv run ezviz-monitor install` lần đầu. Kỳ vọng: trong ≤ 90 giây báo cài xong; nếu macOS chặn ghi vào `~/Documents` thì in hướng dẫn cấp quyền, lỗi khác thì in đúng lỗi đó (R9).

### US2: Bắt kịp lúc Mac tắt
1. `uv run ezviz-monitor stop`. Tạo vài sự kiện (đi qua camera), đợi 5 phút.
2. `uv run ezviz-monitor start`. Kỳ vọng:
   - trong ≤ 5 phút có ảnh mới trong `data/snapshots/<camera>/` và dòng `source: "catchup"` (SC-001);
   - có **1** tin tổng hợp.
3. `uv run ezviz-monitor restart` 10 lần, rồi `uv run ezviz-monitor validate-data`. Kỳ vọng: không có dòng trùng (SC-003).
4. Ngoài giờ mở cửa, gập máy cho Mac ngủ ít nhất 10 phút; trong lúc đó đi qua camera vài lần. Mở máy. Kỳ vọng: các sự kiện có `source: "catchup"`, chỉ **1** tin tổng hợp, không có tin riêng cho từng sự kiện (FR-002).

### US3: Bất thường và thông báo theo giờ
Để thử ngay mà không phải chờ, tạm đặt `open_start`/`open_end` trong `config.toml` để giờ hiện tại rơi **ngoài** khung giờ, rồi `restart`.
1. Đi qua camera. Kỳ vọng: trong ≤ 2 phút có thông báo macOS và tin Telegram kèm ảnh; dòng metadata có `abnormal: true`, `window: "after_hours"` (SC-002). Đi qua thêm vài lần trong 1 phút: tin đầu đến ngay, các lần sau được gộp thành 1 tin tiếp theo.
2. Đặt lại khung giờ để giờ hiện tại nằm **trong** giờ mở cửa, rồi đi qua camera. Kỳ vọng: **không** có thông báo; dòng metadata có `window: "customer_count"`.
3. Rút điện 1 camera. Kỳ vọng: báo offline đúng 1 lần trong ≤ 5 phút. Cắm lại thì báo online trở lại (SC-006).

### US4: Ảnh định kỳ
Trong giờ mở cửa (có thể dùng khung giờ tạm như trên), chạy 30 phút. Kỳ vọng:
- camera cửa có khoảng 30 ảnh `scheduled`, camera khác khoảng 2 ảnh;
- ngoài giờ thì không có ảnh `scheduled` nào.

### US5: Sức khoẻ camera và thẻ nhớ
`uv run ezviz-monitor status` hiện online/offline và trạng thái thẻ nhớ. Rút thẻ nhớ khỏi một camera thì trong ≤ 6 giờ (hoặc ngay khi `restart`) có cảnh báo "không có thẻ".

### US6: Thư mục dữ liệu cho ChatGPT
1. `uv run ezviz-monitor validate-data` đạt (SC-004).
2. Tìm secret trong dữ liệu và log, kỳ vọng không ra kết quả nào (SC-007):

```bash
grep -rF "$(grep ^EZVIZ_APP_SECRET= .env | cut -d= -f2)" data ~/Library/Logs/ezviz-monitor && echo "LỘ SECRET" || echo "OK"
```

3. Upload `README_for_ChatGPT.md`, `events.jsonl` và ảnh của 1 ngày lên ChatGPT. Kỳ vọng: không phải sửa hay đổi tên file nào (SC-005).

### US7: Clip đếm khách (thử nghiệm, cần S0-4 đạt)
1. Để tool chạy qua một buổi sáng thật, hoặc dùng khung giờ tạm ngắn, khoảng 20 phút.
2. Từ `open_end` + 15 phút, kỳ vọng:
   - trong ≤ 30 phút có các file `data/clips/C6N/*.mp4`, mỗi file ≤ 60 giây (SC-010);
   - mỗi lượt có người nằm trong ít nhất một clip;
   - có dòng `coverage` với `id` = `coverage-<ngày>-C6N`;
   - cắt clip xong thì có tin tổng kết (FR-040).
3. Thử dự phòng: đặt `clips.enabled = false` trước lúc xử lý buổi sáng (có thể dùng khung giờ tạm). Kỳ vọng: không có clip; `coverage.clip_fallback_reason` có giá trị; tin tổng kết có cảnh báo không lấy được video (FR-032).
4. Chạy lại `uv run ezviz-monitor clips --date <hôm đó>`. Kỳ vọng: thêm một dòng `coverage` cùng `id` (dòng cuối có hiệu lực), không tạo clip trùng, không gửi lại tin tổng kết; `validate-data` vẫn đạt.
5. Trong ít nhất 3 buổi sáng có clip, so số khách ChatGPT đếm với số đếm tay. Kỳ vọng: lệch ≤ 10% (SC-009).

## Gỡ cài đặt

```bash
uv run ezviz-monitor uninstall
```

Lệnh này gỡ LaunchAgent nhưng **giữ** `data/`, `config.toml` và `.env` (FR-038).
