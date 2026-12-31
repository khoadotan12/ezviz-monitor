# App macOS "EZVIZ Monitor"

App SwiftUI có icon trên Dock, quản lý việc giám sát thay cho LaunchAgent chạy nền cũ. Từ 1.1.0 backend viết bằng Swift (`ezviz-backend`). App chạy nó như một tiến trình con (`ezviz-backend serve`) và trao đổi với nó bằng JSON Lines; chi tiết ở [contracts/ipc.md](../specs/002-macos-app/contracts/ipc.md).

## Build

Cần Xcode (Swift 5.10 trở lên).

```bash
macos/scripts/build_app.sh
```

Script tạo `build/EZVIZ Monitor.app` (khoảng 7 MB) gồm:
- app SwiftUI (`Contents/MacOS/EZVIZMonitor`) và icon `assets/EZVIZ-Monitor.icns`;
- backend Swift (`Contents/MacOS/ezviz-backend`), máy chạy app không cần Python;
- chữ ký ad-hoc, đủ để chạy trên chính máy đã build.

Muốn đóng gói như 1.0.x, kèm Python và backend `ezviz_monitor` (khoảng 100 MB, cần [uv](https://docs.astral.sh/uv/)): đặt `EZVIZ_BUNDLE_PYTHON=1` trước lệnh trên.

Có thể chỉ định thư mục đầu ra: `macos/scripts/build_app.sh ~/Desktop/out`.

Test:

```bash
uv run --system-certs pytest
```

```bash
cd macos && swift test
```

## Cài đặt

1. Kéo `build/EZVIZ Monitor.app` vào `/Applications` (hoặc `~/Applications`).
2. Mở app. Lần đầu, app hỏi **thư mục dự án**: chọn thư mục có `config.toml` và `.env` (thư mục `ezviz-monitor`). App dùng lại nguyên cấu hình, secret và dữ liệu đang có, không tạo bản mới.
3. macOS có thể hỏi quyền cho app đọc thư mục Documents: bấm Cho phép.
4. Chưa có `config.toml` thì chạy lệnh setup một lần theo [huong-dan-thiet-lap.md](huong-dan-thiet-lap.md).

## Chuyển từ LaunchAgent cũ

Nếu LaunchAgent `com.local.ezviz-monitor` còn cài, app hiện thông báo **Chuyển đổi…** ở đầu cửa sổ và không cho bắt đầu giám sát, để không có hai tiến trình cùng theo dõi một camera. Bấm Chuyển đổi → xác nhận, app sẽ:

1. Dừng LaunchAgent (`launchctl bootout`), chờ tới khi nó thoát hẳn.
2. Chuyển file plist từ `~/Library/LaunchAgents` sang `~/Library/Application Support/ezviz-monitor/migrated/com.local.ezviz-monitor.<thời gian>.plist.bak`. File được giữ lại, không xoá, nên launchd không tự chạy lại giám sát nữa.
3. Gỡ app phụ cũ `~/Applications/EZVIZ Monitor.app`, nhưng chỉ khi kiểm tra đúng là app phụ do tool tạo (bundle id `com.local.ezviz-monitor`, chỉ chứa script mở thư mục dữ liệu). App mới có bundle id khác (`com.local.ezviz-monitor.app`).

`config.toml`, `.env`, `data/` và state DB không bị đụng tới. Lệnh tương đương:

```bash
uv run ezviz-monitor migrate-launchagent --check
```

```bash
uv run ezviz-monitor migrate-launchagent
```

Muốn quay lại LaunchAgent: thoát app, chép file `.plist.bak` về `~/Library/LaunchAgents/com.local.ezviz-monitor.plist`, rồi chạy `uv run ezviz-monitor install --force`.

Khi app đã cài, `ezviz-monitor install` và bước tự chạy của `setup` không tạo LaunchAgent nữa, trừ khi dùng `--force`.

## Sử dụng hằng ngày

- **App mở là giám sát**, kể cả ngoài giờ mở cửa; không có nút bắt đầu. Backend lỗi thì app báo lỗi và tự thử lại sau 1, 5 rồi 15 phút; Mac thức dậy hoặc lưu cài đặt thì thử lại ngay.
- Không có nút Dừng hay Khởi động lại: giám sát chỉ dừng khi thoát app. Lưu cài đặt thì app tự khởi động lại backend để áp dụng.
- **Đóng cửa sổ** chỉ ẩn cửa sổ, giám sát vẫn chạy. Bấm icon trên Dock để mở lại.
- **Cmd+Q** hoặc Quit trên Dock: app gửi lệnh dừng cho backend, chờ nó thoát (tối đa khoảng 8 giây, quá hạn thì buộc dừng) rồi mới thoát. Không để sót tiến trình Python.
- Đã thoát app thì giám sát không tự chạy lại. Muốn app tự mở, bật **Mở EZVIZ Monitor khi đăng nhập** trong Settings (Cmd+,); app mở là giám sát chạy.
- Đổi ngôn ngữ (Tiếng Việt / English) ở Settings → Chung → **Ngôn ngữ**: có hiệu lực ngay, không khởi động lại giám sát. Thanh menu của macOS đổi theo ở lần mở app sau. Tin Telegram, thông báo macOS, file log và README cho ChatGPT vẫn là tiếng Việt.
- Thẻ camera không còn công tắc Theo dõi. Bật/tắt camera trong Settings → Camera.
- Chạy app thứ hai, hoặc chạy `ezviz-monitor run` trong lúc app đang giám sát, đều bị khoá (`run.lock` trong state dir) từ chối.

### Các màn hình

| Màn hình | Nội dung |
|----------|----------|
| Tổng quan | Đang mở cửa, Ngoài giờ hoặc Hôm nay nghỉ, nút **Hôm nay nghỉ** / **Mở cửa lại** và **Đặt lịch nghỉ…**, số ảnh và số video thẻ nhớ hôm nay / tổng, số ảnh và video sẽ bị xoá vào ngày mai, dung lượng dữ liệu; mỗi camera một thẻ: online/offline, ảnh gần nhất (bấm để xem lớn), lần chụp gần nhất và tới, Chụp ngay, Mở thư mục ảnh |
| Thư viện ảnh | Lọc theo ngày, camera, khung giờ; ảnh tải dần khi cuộn; xem ảnh gốc, mở trong Finder |
| Video thẻ nhớ | Tải video lịch sử theo khoảng giờ, xem các file đã tải và mở thư mục trong Finder |
| Hoạt động | Kết nối camera, kết quả chụp, lỗi API và thử lại, vòng đời giám sát; lọc theo mức độ và nhóm; Mở thư mục log |
| Settings | Chung (ngôn ngữ, thư mục dữ liệu, số ngày lưu, khởi động), Lịch chụp (giờ mở cửa, ngày nghỉ, chu kỳ từng camera), Camera, Thông báo (macOS, Telegram), Kết nối (kiểm tra kết nối EZVIZ) |

### Video thẻ nhớ

1. Cài ffmpeg và ffprobe trên Mac bằng `brew install ffmpeg` nếu chưa có.
2. Mở **Video thẻ nhớ**, chọn camera, ngày và khoảng giờ Việt Nam trong cùng ngày. Bấm **Tải video thẻ nhớ**. Có thể tải ngay cả khi giám sát đã dừng.
3. Giữ Mac thức trong lúc tải. Thời gian tải thường gần bằng độ dài video. Mỗi file chứa tối đa 5 phút theo yêu cầu cộng vài giây đệm. Với khoảng dài hơn, app hiển thị dự toán trước khi tải.
4. Bấm **Xem** để phát file hoặc biểu tượng thư mục để hiện trong Finder. Nếu hủy hoặc gián đoạn, chọn lại cùng khoảng giờ để tải những phần còn thiếu.

Các file MP4 không tiếng ở `data/playback/<camera>/YYYY-MM-DD/` được dọn theo ngày (xem **Dọn ảnh và video theo ngày**). Tên file ghi khoảng giờ yêu cầu. Khi đối chiếu nhiều đoạn, xem đồng hồ trong hình để tránh đếm trùng. Cấu hình cắt clip sự kiện tự động không ảnh hưởng đến chức năng này.

### Tự tải video thẻ nhớ (005)

Khi đang giám sát (kể cả khi đóng cửa sổ), app tự tải video giờ mở cửa của từng camera bật **Tự tải video thẻ nhớ** (Settings → Lịch chụp; mặc định bật cho C6N và H3C):

- 15 khung 30 phút mỗi camera: 06:00–06:30 … 13:00–13:30. Khung chỉ được tải sau giờ kết thúc 8 giây, nên không bao giờ xin video tương lai; khung cuối tải sau giờ đóng cửa.
- Mở app, Mac thức dậy hoặc có mạng lại: tải bù các khung đã qua của hôm nay từ 06:00. Ví dụ bật lúc 09:12 thì tải 06:00–09:00, rồi 09:00–09:30 sau 09:30:08.
- Dùng chung đường tải với màn Video thẻ nhớ: MP4 tốc độ thường, mỗi file 5 phút, tối đa 8 luồng cho cả tải tay lẫn tự tải, thử 4× → 2× → 1×, thử lại phần thiếu tối đa 3 lần rồi ghi khoảng thiếu. Đoạn đã có (kể cả do tải tay) không tải lại.
- Mac mất mạng hoặc ngủ giữa lúc tải: không tính là một lần thử. Phần đã tải được giữ, thẻ camera ghi "chờ có mạng lại", app hỏi lại mỗi phút và tải tiếp khi có mạng (trong hạn giữ video).
- Lỗi tạm thời khác (camera offline, camera đang bận, đĩa gần đầy, máy chủ EZVIZ ngắt kết nối) thì khung chờ 10 phút rồi thử lại, tối đa 6 lần. Thoát app thì huỷ êm, giữ file đã xong và tải tiếp lần sau.
- Mỗi lượt (tất cả camera xong) gửi **một** thông báo: "Đã tải xong video 08:00–08:30 · C6N 6/6 · H3C 6/6" hoặc "Video 08:00–08:30 còn thiếu · C6N đủ · H3C thiếu 08:15–08:20". Tải bù lúc mở app gộp thành một tin. Chi tiết khoảng thiếu ghi trong **Hoạt động**.
- Thẻ camera trên Tổng quan hiện khung đang tải và tiến độ, lượt tới, kết quả gần nhất và khoảng còn thiếu hôm nay.

### Dọn ảnh và video theo ngày

Mỗi ngày một lần, app **hỏi** trước khi xoá ảnh trong `data/snapshots/` và video trong `data/playback/` từ ngày N-4 trở về trước (đổi số ngày trong Settings → Chung), tính theo ngày trong tên file. Ví dụ ngày 22/12 hỏi xoá ngày 18/12 và mọi ngày cũ hơn còn file, kể cả ngày app không chạy và ngày cũ bạn vừa tải lại từ thẻ nhớ. Hộp thoại ghi rõ ngày, số ảnh, số video và dung lượng.

- **Xoá**: xoá đúng những file đã liệt kê lúc hỏi. File xuất hiện sau đó để hôm sau hỏi lại.
- **Huỷ** (hoặc phím Esc): không xoá gì. Hôm sau app hỏi lại các ngày đó cùng với ngày N-4 mới. Phím Return không xoá.
- Không trả lời thì không xoá gì; hộp thoại vẫn chờ và không cản Cmd+Q hay tắt máy.

App hỏi lúc bắt đầu giám sát lần đầu trong ngày, hoặc trong vòng một giờ sau 0 giờ nếu app đang chạy. Dòng `events.jsonl` và clip quá `retention_days` (30 ngày) được hỏi trong cùng hộp thoại. App không đụng tới file đang tải, file tạm, file tên lạ, symlink và mọi thư mục khác. Dòng cũ có thể trỏ tới ảnh đã dọn; `validate-data` coi đó là "đã dọn", không phải lỗi. Xem trước: `uv run --system-certs ezviz-monitor cleanup --dry-run`. Lệnh `cleanup` (chỉ chạy khi app đã thoát) xoá ngay, không hỏi. `ezviz-monitor run` không có hộp thoại nên không tự xoá.

### Ngày nghỉ (010)

Ngày quán đóng cửa thì app mở lên cũng không tự chụp ảnh và không tự tải video. Có hai cách đặt, dùng chung một danh sách và có hiệu lực ngay:

- **Tổng quan → Hôm nay nghỉ**: cho hôm nay. Lượt video đang tải sẽ dừng. **Mở cửa lại** thì app chụp tiếp và tải bù video các khung đã qua.
- **Tổng quan → Đặt lịch nghỉ…** (hoặc Settings → Lịch chụp → Ngày nghỉ): chọn từ ngày – đến hết ngày trong vòng một năm tới, bỏ lúc nào cũng được.

**Video và ảnh tự chụp của ngày nghỉ bị xoá sau giờ đóng cửa.** Tới 13:30 mà chưa bấm Mở cửa lại thì app xoá video thẻ nhớ và ảnh định kỳ của ngày đó lưu trước lúc đặt nghỉ; đặt nghỉ sau 13:30 thì xoá ngay. App không chạy lúc 13:30 thì xoá ở lần chạy sau. Ảnh Chụp ngay, ảnh kèm sự kiện, clip và video tải tay sau lúc đặt nghỉ được giữ. Dòng của ảnh đã xoá trong `events.jsonl` được ghi lại là `image_status: "missing"`; ảnh định kỳ đã xoá không lấy lại được. Mở cửa lại sau khi đã xoá, trong cùng ngày, thì app tải lại từ thẻ nhớ nếu thẻ còn video.

Ngày nghỉ được coi là ngoài giờ cả ngày: sự kiện và cảnh báo vẫn như ngoài giờ, Chụp ngay và tải tay vẫn dùng được. Khung video còn dở của ngày trước đó chờ tới ngày mở cửa kế tiếp mới tải. Dữ liệu cho ChatGPT ghi rõ ngày nghỉ: bản ghi `coverage` có `store_closed: true` và `note` "Ngày 26/12/2026 quán đóng cửa, không thống kê khách.", README có danh sách ngày nghỉ và yêu cầu báo cáo phải có dòng đó.

### Ảnh định kỳ

Trong giờ mở cửa (mặc định 06:00–13:30, Asia/Ho_Chi_Minh) app chụp ảnh từng camera theo chu kỳ riêng: mặc định camera cửa (C6N) 60 giây, H3C 5 phút, tối thiểu 30 giây. **Chụp ngay** thành công dời lượt kế tiếp của đúng camera đó: H3C chụp tay lúc 09:03:20 thì lượt tự động kế tiếp là 09:08:20; chụp lúc 13:28 thì lượt tới là 06:00 sáng hôm sau. Chụp lỗi không đổi lịch. Lịch giữ nguyên qua khởi động lại và khi Mac thức dậy. Mỗi ảnh lưu ở `data/snapshots/<camera>/YYYY-MM-DD_HH-MM-SS.jpg` kèm một dòng `type: "scheduled"` trong `events.jsonl`. Ảnh **Chụp ngay** cũng ghi `type: "scheduled"` nhưng `source: "manual"`.

Camera offline, đĩa còn dưới `min_free_gb`, lỗi tải ảnh: lượt đó bỏ qua và ghi vào Hoạt động. Bị EZVIZ giới hạn lượt gọi: giãn chu kỳ. Mac ngủ dậy: không chụp bù dồn dập, lịch chạy tiếp từ thời điểm thức dậy.

## Bảo mật

- appKey/appSecret không bao giờ hiện trong app: Settings chỉ ghi "Đã đặt" và 4 ký tự cuối của appKey.
- Token bot Telegram nhập trong ô ẩn, gửi cho backend qua stdin (không qua tham số dòng lệnh) và chỉ được ghi vào `.env` (quyền 0600).
- App không đổi cài đặt mã hoá hay cảnh báo của camera. Camera đang mã hoá chỉ được đánh dấu để bạn tự tắt trong app EZVIZ.

## Smoke test bản đóng gói

```bash
macos/scripts/smoke_app.sh "build/EZVIZ Monitor.app"
```

Chạy bản `.app` với workspace, state, log và UserDefaults riêng trong thư mục tạm. App tự chụp ảnh cửa sổ của chính nó, đóng rồi mở lại cửa sổ, dừng giám sát, thoát như Cmd+Q, rồi script kiểm tra không còn tiến trình nào. Kết quả ở `out/report.json` và các file PNG. Không đụng dữ liệu hay cài đặt thật.

## So với bản Python hằng ngày (100)

Đã gỡ ngày 30/12/2026, giờ chỉ còn bản Swift chạy. Từ 28/12 đến 30/12, lịch `com.local.ezviz-monitor.compare` cho bản Python 1.0.12 tải lại một khung video mỗi ngày để so; cả ba ngày đều đạt. Kết quả còn ở `~/Library/Logs/ezviz-monitor/so-sanh-python.txt`. Muốn so lại thì xem `scripts/install_daily_compare.sh`.

## Quay lại 1.0.12

Bản 1.1.x không đổi cấu trúc dữ liệu và trạng thái, nên cài lại bản cũ là chạy tiếp. Trên máy đã chuyển ngày 28/12/2026, bản cũ nằm ở `~/Library/Application Support/ezviz-monitor-1.0.12-backup/EZVIZ-Monitor-1.0.12.zip`: thoát app, giải nén, chép đè vào `~/Applications`, mở lại. Giữ nguyên `config.toml`, `data/` và state hiện tại; không chép các file đó từ bản sao lưu.

## Gỡ lỗi

| Hiện tượng | Cách xử lý |
|------------|------------|
| Báo "LaunchAgent cũ đang chạy giám sát" | Bấm Chuyển đổi ở đầu cửa sổ. |
| Báo `locked` | Một tiến trình khác đang giám sát: kiểm tra `pgrep -fl "ezviz-backend|ezviz_monitor"`, dừng nó, hoặc chuyển đổi LaunchAgent. |
| "Không tìm thấy Python" | Chỉ gặp khi đã chuyển app sang backend Python cũ. Dùng bản app đóng gói bằng `build_app.sh`, hoặc chạy `uv sync` trong thư mục dự án. |
| Backend dừng bất thường | Xem trang Hoạt động và log ở `~/Library/Logs/ezviz-monitor/` (nút Mở log). |
| Chụp ngay báo "proxy … chặn máy chủ ảnh EZVIZ" hoặc `CERTIFICATE_VERIFY_FAILED` | Backend dùng proxy trong biến `HTTPS_PROXY` nếu có. App mở từ Finder/Dock không có biến này; nếu mở bằng `open` từ terminal có đặt proxy thì app thừa hưởng nó. Mở lại app từ Dock, hoặc dùng mạng không chặn cổng 8444 của `*.ezvizlife.com`. |
| Một dòng vẫn là tiếng Việt khi đã chọn English | Câu đó chưa có trong `macos/Sources/EZVIZMonitorCore/MessageCatalog.swift`; thêm một dòng `câu Việt => câu Anh`. |
| Không thấy app trong Mục đăng nhập | Settings → Chung → bật lại; nếu macOS cần duyệt, bấm Mở Cài đặt. |
