# Research: EZVIZ Monitor

**Feature**: `001-ezviz-monitor-export` | **Date**: 2026-12-15 | **Plan**: [plan.md](plan.md)

Nguồn chính là tài liệu chính thức của EZVIZ Open Platform. Bản HTML cũ đã chuyển sang một trang web dạng app không đọc được, nên phải đọc bản lưu 2022–2023 trên Wayback Machine. Chi tiết có thể đã thay đổi. Mọi điểm ghi **chưa kiểm chứng** phải được thử với token thật trong Spike S0, trước khi làm các phần phụ thuộc vào chúng.

---

## R1. Nguồn dữ liệu: EZVIZ Open Platform API (cloud)

- **Decision**: Dùng EZVIZ Open Platform (`/api/lapp/...`), xác thực bằng appKey/appSecret. Mọi lệnh gọi dùng POST `application/x-www-form-urlencoded`. Thành công khi `code == "200"`.
- **Rationale**: Camera và Mac không cùng mạng, nên RTSP/ONVIF trong LAN bị loại. Open Platform có tài liệu chính thức và không cần mật khẩu tài khoản EZVIZ của người dùng.
- **Alternatives considered**:
  - *API của app EZVIZ* (thư viện pyEzviz, tích hợp Home Assistant): không có tài liệu, phải dùng username/password tài khoản người dùng, và có thể hỏng khi app cập nhật. **Không chọn**. Chỉ giữ làm phương án dự phòng nếu Open Platform thiếu tính năng sống còn.
  - *RTSP/ONVIF*: cần thiết bị trong cùng LAN. Người dùng đã từ chối đặt máy chạy 24/7.

## R2. Xác thực và vùng (region)

- **Decision**:
  - Gọi `POST https://open.ezvizlife.com/api/lapp/token/get` với `appKey`, `appSecret`. Kết quả gồm `accessToken`, `expireTime` (epoch ms) và `areaDomain`.
  - Mọi lệnh gọi sau dùng `{areaDomain}/api/lapp/...`. Không hard-code host vùng (iusopen, ieuopen, isgpopen…).
  - Token sống **7 ngày**. Lưu token vào state DB (không phải `.env`, không phải thư mục dữ liệu).
  - Lấy token mới khi còn dưới 1 ngày hoặc khi gặp lỗi `10002`. Gọi `token/get` càng ít càng tốt vì tốn quota.
- **Mã lỗi phải hiểu** (dùng cho thông báo tiếng Việt ở FR-037): `10001` sai tham số, `10002` token hết hạn, `10005` appKey bị khoá, `10017` appKey không tồn tại, `10030` appKey/appSecret không khớp.
- **Liên kết với tài khoản đang sở hữu camera** (**chưa kiểm chứng**, S0-1):
  - Phỏng đoán: đăng nhập trang developer quốc tế bằng chính tài khoản app EZVIZ, nên camera của tài khoản đó hiện ra luôn.
  - Nếu không hiện, có thể thêm camera vào tài khoản developer bằng `/api/lapp/device/add` (cần `validateCode`). Nhưng lệnh này thất bại nếu camera đang thuộc tài khoản khác, nên **không** tự động làm. Chỉ hướng dẫn trong tài liệu thiết lập.

## R3. Danh sách camera, trạng thái online, mã hoá

- **Decision**:
  - `/api/lapp/device/list`: phân trang `pageStart` từ 0, `pageSize` 50. Lấy `deviceSerial`, `deviceName`, `status` (0 offline, 1 online), `isEncrypt`.
  - `/api/lapp/device/info` lấy chi tiết từng camera.
  - Lệnh thiết lập liệt kê **toàn bộ** camera từ `device/list` để người dùng chọn (FR-035). Serial nhập tay được đối chiếu với danh sách này.
- **Mã hoá video**:
  - Đọc `isEncrypt`. Nếu bằng 1, lệnh thiết lập đề nghị tắt bằng `/api/lapp/device/encrypt/off` (`deviceSerial` + `validateCode` là 6 chữ in hoa dưới đáy camera).
  - Phải được người dùng đồng ý từng camera. Nếu người dùng từ chối, hướng dẫn tắt trong app.
- **Theo dõi online/offline**: hỏi `device/list` mỗi **2 phút**. Một lệnh gọi lấy được mọi camera nên rẻ, và còn dư thời gian cho mục tiêu báo offline trong 5 phút (SC-006) khi cloud chậm vài phút mới đánh dấu camera offline (độ trễ này chưa kiểm chứng). Chỉ ghi bản ghi `status` và gửi thông báo khi trạng thái **thay đổi**.

## R4. Thẻ nhớ (SD)

- **Decision**:
  - `/api/lapp/device/status/get` trả về `diskNum` và `diskState`. `diskState` là chuỗi, mỗi ký tự ứng với một thẻ: `0` bình thường, `1` sai loại thẻ, `2` chưa format, `3` đang format, `-` không báo.
  - `diskNum == 0` nghĩa là không có thẻ, phải cảnh báo.
  - Kiểm tra lúc khởi động và mỗi 6 giờ (FR-013).
- **Giới hạn**: API **không trả dung lượng thẻ**. Spec đã ghi "nếu dịch vụ cung cấp", nên `status` chỉ hiện "không có dữ liệu dung lượng". Không coi đây là lỗi.

## R5. Sự kiện cảnh báo (alarm) và bắt kịp

- **Decision**:
  - Dùng `/api/lapp/alarm/device/list` cho từng camera: `startTime`/`endTime` (epoch ms), `alarmType=-1`, `status=2` (đã đọc và chưa đọc), `pageSize=50`.
  - **Polling mỗi 60 giây**. Sự kiện bất thường đầu tiên được báo ngay khi thấy, không chờ gộp, nên kịp mục tiêu báo trong 2 phút (SC-002).
  - **Bắt kịp**: lấy từ checkpoint của camera đến hiện tại. Tối đa **7 ngày**, đây là giới hạn của dịch vụ. Khoảng cũ hơn ghi vào `coverage` là "không lấy lại được". Camera chưa có checkpoint (lần chạy đầu) chỉ lấy **24 giờ** gần nhất, để lần đầu không phải tải dồn 7 ngày.
  - **Khử trùng**: dùng `alarmId` làm khoá. Bản ghi `id` = `ezviz-<alarmId>`. Bảng `seen_alarm` trong state DB giúp không lưu trùng (FR-008, SC-003).
  - Mỗi lần poll lấy lùi lại 10 phút trước checkpoint, vì sự kiện có thể lên cloud trễ. Bảng `seen_alarm` loại phần trùng.
- **Các trường dùng**: `alarmId`, `alarmType`, `alarmName`, `alarmTime` (ms), `channelNo`, `isEncrypt`, `alarmPicUrl`, `preTime`, `delayTime`, `deviceSerial`.
- **Mã loại sự kiện**:
  - Đã biết: `10002` = phát hiện chuyển động; `10013` = vượt đường kẻ; `10014` = xâm nhập vùng.
  - **Mã "phát hiện người" của H3C/C6N chưa biết** (S0-2). Vì vậy:
    - Lưu nguyên `alarmType` và `alarmName`.
    - Tập mã tính là "người" (`person_alarm_types`) để trong config. Spike điền giá trị mặc định.
    - Ngoài giờ mở cửa, mặc định **mọi loại** đều là bất thường (FR-039), nên chưa cần biết mã chính xác.
- **Ảnh sự kiện**:
  - Tải `alarmPicUrl` ngay khi thấy, vì URL có thể hết hạn.
  - Nếu ảnh vẫn bị mã hoá (`isEncrypted=1` trong URL), lưu metadata với `image_status: "encrypted"` và gợi ý tắt mã hoá.
  - Tool **không giải mã** ảnh hay video. Spec yêu cầu camera được theo dõi phải tắt mã hoá; mã xác minh chỉ dùng cho `device/encrypt/off`.
  - Cách giải mã ảnh **chưa có tài liệu**, nên không làm (S0-3).
- **Đẩy sự kiện (push)**: kênh nhận tin của EZVIZ chỉ dành cho tài khoản doanh nghiệp. Bật lên sẽ **khoá đăng nhập app EZVIZ thường** và sự kiện không còn xuất hiện trong `alarm/list`. **Không dùng**, chỉ polling.

## R6. Chụp ảnh định kỳ

- **Decision**:
  - `/api/lapp/device/capture` (`deviceSerial`, `channelNo=1`) trả về `picUrl`, sống 2 giờ. Tải về ngay.
  - Mỗi camera cách nhau **≥ 4 giây** giữa 2 lần chụp; gọi dồn sẽ gặp lỗi `20008`.
  - Chỉ chụp trong giờ mở cửa (FR-010). Camera cửa 1 phút, camera khác 15 phút. Giới hạn dưới cấu hình là 30 giây.
- **Lỗi cần xử lý**: `20007` camera offline (bỏ qua và ghi lại, FR-011), `60017` chụp thất bại, `10051` không có quyền.
- **Chưa kiểm chứng**: H3C/C6N có hỗ trợ `capture` không (S0-5). Nếu không, dữ liệu dự phòng chỉ còn ảnh sự kiện.

## R7. Clip video khi có người (thử nghiệm) — RỦI RO CAO NHẤT

- **Phát hiện**:
  - Không có API tải file video trên thẻ nhớ, cũng không tìm thấy API liệt kê file ghi hình.
  - Chỉ có **phát lại dạng stream**: `/api/lapp/v2/live/address/get` với `type=2` (phát lại thẻ nhớ), `protocol` 2=HLS / 4=FLV, `startTime`/`stopTime` (`"YYYY-MM-DD HH:MM:SS"`), `quality=2` (mượt), `code` (mã xác minh nếu camera mã hoá). Kết quả là `data.url`.
  - Tài liệu tiếng Trung gắn `type=2` với địa chỉ `ezopen://`, mà `ezopen` thì **ffmpeg không đọc được**.
  - **Chưa kiểm chứng** việc HLS/FLV với `type=2` có trả về link phát lại hay không, cũng như endpoint v2 có trên host quốc tế không.
- **Decision**: Làm clip theo kiểu "chỉ tải đúng đoạn cần", không tải cả 6 giờ:
  1. Hết giờ mở cửa, lấy các sự kiện "người" của camera cửa trong khung giờ.
  2. Tính cửa sổ clip: `[t − 5s, t + 10s]`, gộp các cửa sổ cách nhau dưới 10 giây, mỗi clip tối đa 60 giây (FR-030a).
  3. Với mỗi cửa sổ: lấy URL phát lại HLS/FLV `type=2` có `startTime`/`stopTime` đúng cửa sổ, rồi ghi bằng `ffmpeg` (`-t <duration>`). Sau đó nén lại 720p, 10 fps, H.264, bỏ tiếng: `-vf scale=-2:720,fps=10 -c:v libx264 -crf 28 -an`.
  4. Mỗi lần chỉ tải 1 clip, cấu hình được tối đa 2, vì gói miễn phí giới hạn 3 kênh đồng thời và băng thông 1 Mbps.
- **Nguồn cloud (FR-029)**: nếu camera có gói lưu trữ cloud (`cloudStatus = 1` từ `device/status/get`), `probe-playback` thử thêm `type=3` (phát lại từ cloud) với cùng cách ghi. Ưu tiên thẻ nhớ vì không phụ thuộc gói trả phí.
- **Cổng quyết định (Spike S0-4)**: lệnh `probe-playback` thử tải 1 phút phát lại từ camera cửa.
  - **Thành công**: bật tính năng clip mặc định.
  - **Thất bại**: `clips.enabled = false`. Tool tự chuyển sang dữ liệu dự phòng (ảnh sự kiện và ảnh định kỳ, FR-032), ghi lý do vào `coverage` và báo một lần.
  - Phương án thay thế **chưa đưa vào plan**: ghi live stream (`type=1`) liên tục trong giờ mở cửa khi Mac mở, rồi cắt clip từ bộ đệm. Lý do: tốn băng thông (~2–3 GB/ngày), có thể tốn phí lưu lượng (0,4 USD/GB vượt hạn mức), và chỉ chạy khi Mac mở từ 6h. Nếu S0-4 thất bại, phải hỏi người dùng trước khi làm.
- **Thời gian xử lý**: phát lại có thể chạy ở tốc độ thực (1x). 40 clip × ~20 giây chỉ mất khoảng 15 phút, đạt mục tiêu 30 phút (SC-010). SC-010 chỉ cam kết cho ngày có ≤ 80 clip; ngày đông hơn có thể vượt 30 phút. Tool xử lý clip theo thứ tự thời gian, chạy tiếp ở nền, và ghi tiến độ vào `status`.

## R8. Quota, gói developer, giới hạn

- Mã lỗi giới hạn: `10006` IP bị chặn, `10007` hết lượt gọi, `10029` gọi quá nhanh, `60048` vượt băng thông.
- Quota theo ngày của gói miễn phí **không được công bố**.
- **Decision**: lịch gọi tiết kiệm:
  - alarm 60 giây một lần cho mỗi camera;
  - `device/list` 2 phút một lần (một lệnh gọi cho tất cả camera);
  - `status/get` 6 giờ một lần;
  - token mỗi 7 ngày.
  Khi gặp `10029`, `10007`, `60048`: lùi dần thời gian gọi (exponential backoff tới 15 phút) và báo **một lần**.
- **Rủi ro cần người dùng biết** (S0-6, chưa kiểm chứng):
  - Trang developer ghi gói miễn phí là **"120 ngày, 10 thiết bị, 1 Mbps, 3 kênh đồng thời"**, gói E1 là 599,99 USD/năm.
  - Cần xác nhận hết 120 ngày thì API còn dùng được không.
  - Cần xác nhận giới hạn "10 thiết bị" tính trên số camera trong tài khoản hay số camera gọi API. Tài khoản người dùng có nhiều camera.

## R9. Ngôn ngữ, đóng gói, chạy nền trên macOS

- **Decision**:
  - Python **3.11** (đã có qua `uv`; có `tomllib` sẵn), quản lý bằng **uv** (`pyproject.toml`, `uv sync`), entry point là `ezviz-monitor`.
  - Chạy nền bằng **LaunchAgent** `~/Library/LaunchAgents/com.local.ezviz-monitor.plist` với `RunAtLoad=true` (FR-001), `KeepAlive=true` + `ThrottleInterval=30` (FR-003), `WorkingDirectory` là thư mục dự án, và `PATH` có `/opt/homebrew/bin` để gọi được `ffmpeg`.
  - `start`/`stop` dùng `launchctl bootstrap|bootout gui/<uid>`; `install`/`uninstall` tạo hoặc xoá plist (FR-038).
- **Một tiến trình** (FR-004): dùng `fcntl.flock` trên file lock trong thư mục state. Tiến trình thứ hai thoát với mã 4.
- **Ngủ/thức** (FR-002): vòng lặp dựa trên giờ thật. Sau khi thức, các job đến hạn chạy ngay. Alarm bắt kịp từ checkpoint, nên không cần bắt sự kiện sleep/wake.
- **Rủi ro quyền macOS (TCC)**:
  - Thư mục dự án nằm trong `~/Documents`. Tiến trình do launchd chạy có thể bị chặn đọc/ghi `~/Documents` mà không hiện hỏi.
  - **Mitigation**: `install` chạy agent rồi kiểm tra file heartbeat trong thư mục dữ liệu.
  - Nếu bị chặn, in hướng dẫn cấp quyền *Full Disk Access* (hoặc *Files and Folders → Documents*) cho đúng file python trong `.venv`, kèm đường dẫn cụ thể.
- **Alternatives**:
  - Swift menu-bar app: đẹp hơn nhưng lâu hơn, để sau.
  - Node: không có lợi thế gì.
  - cron: không tự khởi động lại khi lỗi và không chạy lúc đăng nhập.

## R10. Lưu trữ: thư mục dữ liệu (JSONL) và state (SQLite)

- **Decision**: Tách 2 nơi lưu.
  - **Thư mục dữ liệu**: `<project>/data/`, cấu hình được. Bên trong đúng cấu trúc đã thống nhất: `snapshots/<camera>/`, `clips/<camera>/`, `events.jsonl`, `README_for_ChatGPT.md`. Đây là thứ người dùng đưa cho ChatGPT.
  - **State**: `~/Library/Application Support/ezviz-monitor/state.db` (SQLite, quyền 0600) chứa token, checkpoint, `seen_alarm`, trạng thái camera, hàng đợi gửi lại Telegram và tiến độ xử lý từng ngày.
- **Rationale**:
  - Nếu thư mục dữ liệu là gốc dự án, nó sẽ chứa `.env` và mã nguồn. Người dùng kéo cả thư mục vào ChatGPT sẽ **làm lộ secret**, vi phạm FR-022 và SC-007. Vì vậy dữ liệu nằm trong `data/`; cấu trúc bên trong không đổi.
  - Token là secret, nên không được nằm trong thư mục dữ liệu.
  - SQLite cho khử trùng và checkpoint an toàn khi tiến trình bị tắt đột ngột.
- **Ghi `events.jsonl`** (FR-021):
  - Chỉ một tiến trình ghi, nhờ lock.
  - Mỗi bản ghi là **một lần `write()`** của cả dòng kèm `\n`, sau đó `flush()` và `os.fsync()`.
  - Lúc khởi động, nếu dòng cuối không có `\n` thì cắt bỏ phần ghi dở.
- **Dọn dữ liệu** (FR-020): mỗi ngày một lần. Ghi file JSONL mới chỉ gồm các dòng còn hạn ra file tạm, rồi `os.replace()`. Sau đó mới xoá ảnh và clip quá hạn.
- **Tên file**: giờ địa phương, `YYYY-MM-DD_HH-MM-SS`. Trùng tên thì thêm `_2`, `_3`… Ghi ra file tạm rồi `os.replace()`, nên không bao giờ có ảnh chỉ ghi được một nửa.

## R11. Thông báo

- **Decision**:
  - **macOS**: `osascript -e 'display notification ...'`, có sẵn trên máy, không cần cài thêm.
  - **Telegram**: gọi thẳng Bot API bằng `httpx`: `sendMessage`, `sendPhoto`, và `sendMediaGroup` (tối đa 10 ảnh) cho tin tổng hợp.
  - Mỗi thông báo **gửi cả hai kênh** (FR-016).
  - Tin Telegram đi qua **outbox** trong SQLite: thất bại thì thử lại với backoff trong tối đa 24 giờ. Tin quá hạn được gộp thành 1 tin "N thông báo chưa gửi được" khi Telegram gửi lại được, nên không tin nào bị bỏ im lặng.
- **Gộp tin** (FR-015):
  - Lúc bắt kịp: 1 tin tổng hợp cho mỗi lần khởi động, kèm tối đa 10 ảnh.
  - Lúc chạy: sự kiện bất thường đầu tiên gửi ngay; các sự kiện tiếp theo của cùng camera trong 60 giây gộp thành 1 tin gửi sau.
- **Lấy chat ID tự động**: người dùng nhắn `/start` cho bot, lệnh thiết lập gọi `getUpdates` để đọc chat ID, rồi gửi tin thử.

## R12. Chế độ theo giờ

- **Decision**:
  - Chế độ được xác định theo **giờ xảy ra sự kiện**, không theo giờ tool xử lý. Ví dụ: sự kiện lúc 07:10 được bắt kịp lúc 14:00 vẫn là `customer_count` và không tạo thông báo.
  - Giờ mở cửa: `open_start ≤ t < open_end`, theo giờ địa phương của Mac.
  - Việc xử lý buổi sáng (cắt clip, ghi `coverage`) bắt đầu khi `now ≥ open_end + daily_job_delay_minutes` (mặc định 15 phút, để chờ sự kiện của những phút cuối lên cloud trễ) và ngày đó chưa xử lý. Tin tổng kết (FR-040) gửi khi cắt clip xong, hoặc sau 30 phút với số liệu hiện có, ghi rõ còn bao nhiêu clip đang xử lý. Tool đánh dấu từng ngày trong state, xử lý tối đa 7 ngày gần nhất và không xử lý ngày trước lần chạy đầu.

## R13. Bảo mật log

- **Decision**:
  - Log ghi vào `~/Library/Logs/ezviz-monitor/` với `RotatingFileHandler` (5 MB × 5 file).
  - Một `logging.Filter` thay mọi giá trị secret bằng `***`: appKey, appSecret, accessToken, bot token, validateCode.
  - URL ảnh có token cũng được che query string trước khi ghi log.
  - Test SC-007: chạy toàn bộ luồng với secret giả, rồi tìm chuỗi đó trong `data/` và log. Kết quả phải rỗng.

## R14. Kiểm thử

- **Decision**:
  - Dùng `pytest` + `respx` để giả lập HTTP cho EZVIZ và Telegram.
  - Đồng hồ được truyền vào (`Clock`) để test giờ mở cửa và bắt kịp mà không phải chờ thật.
  - Phần clip test với video mẫu do `ffmpeg -f lavfi` tạo ra.
  - Không có test nào gọi API thật. Kiểm tra với API thật nằm trong Spike S0 và [quickstart.md](quickstart.md).

---

## Spike S0: phải chạy với token thật trước khi làm các phần phụ thuộc

| ID | Câu hỏi | Cách kiểm | Nếu thất bại |
|----|---------|-----------|--------------|
| S0-1 | Token và `areaDomain` đúng vùng; tài khoản developer thấy được camera của người dùng | `ezviz-monitor cameras` | Hướng dẫn liên kết tài khoản, hoặc dùng `device/add` (người dùng tự làm) |
| S0-2 | Mã `alarmType` cho "phát hiện người" của H3C/C6N | Đi qua camera, xem sự kiện thô bằng `ezviz-monitor alarms --raw` | Dùng mọi loại sự kiện của camera cửa để cắt clip |
| S0-3 | Ảnh sự kiện tải được, không bị mã hoá, sau khi tắt mã hoá | Như S0-2, mở thử ảnh | `image_status: "encrypted"`, hướng dẫn tắt mã hoá |
| S0-4 | Phát lại thẻ nhớ (hoặc cloud, nếu có gói) qua HLS/FLV có ghi được bằng ffmpeg không | `ezviz-monitor probe-playback --camera C6N --minutes 1` | Tắt clip, dùng dự phòng FR-032; hỏi người dùng về phương án live stream |
| S0-5 | H3C/C6N có hỗ trợ `device/capture` không | `ezviz-monitor probe-capture --camera C6N` | Bỏ ảnh định kỳ, chỉ dùng ảnh sự kiện |
| S0-6 | Giới hạn của gói developer miễn phí (120 ngày, 10 thiết bị, băng thông) | Xem trang tài khoản developer | Báo người dùng chi phí trước khi đi tiếp |
