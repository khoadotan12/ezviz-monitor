# App macOS "EZVIZ Monitor"

App SwiftUI có icon trên Dock, quản lý việc giám sát thay cho LaunchAgent chạy nền cũ. Backend Python (`ezviz_monitor`) vẫn giữ nguyên. App chạy nó như một tiến trình con (`ezviz-monitor serve`) và trao đổi với nó bằng JSON Lines; chi tiết ở [contracts/ipc.md](../specs/002-macos-app/contracts/ipc.md).

## Build

Cần Xcode (Swift 5.10 trở lên) và [uv](https://docs.astral.sh/uv/).

```bash
macos/scripts/build_app.sh
```

Script tạo `build/EZVIZ Monitor.app` (khoảng 100 MB) gồm:
- app SwiftUI (`Contents/MacOS/EZVIZMonitor`) và icon `assets/EZVIZ-Monitor.icns`;
- Python 3.11 độc lập kèm backend và thư viện, trong `Contents/Resources/backend/python`, nên máy chạy app không cần uv hay `.venv`;
- chữ ký ad-hoc, đủ để chạy trên chính máy đã build.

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

- **Bắt đầu / Dừng / Khởi động lại giám sát**: nút trên thanh công cụ hoặc ở trang Tổng quan; phím tắt Cmd+Shift+R để bắt đầu, Cmd+. để dừng.
- **Đóng cửa sổ** chỉ ẩn cửa sổ, giám sát vẫn chạy. Bấm icon trên Dock để mở lại.
- **Cmd+Q** hoặc Quit trên Dock: app gửi lệnh dừng cho backend, chờ nó thoát (tối đa khoảng 8 giây, quá hạn thì buộc dừng) rồi mới thoát. Không để sót tiến trình Python.
- Đã bấm Dừng hoặc đã thoát thì giám sát không tự chạy lại. Muốn tự chạy, bật trong Settings (Cmd+,):
  - **Mở EZVIZ Monitor khi đăng nhập**: thêm app vào Mục đăng nhập của macOS.
  - **Bắt đầu giám sát khi mở app**.
- Chạy app thứ hai, hoặc chạy `ezviz-monitor run` trong lúc app đang giám sát, đều bị khoá (`run.lock` trong state dir) từ chối.

### Các màn hình

| Màn hình | Nội dung |
|----------|----------|
| Tổng quan | Trạng thái, chế độ (giờ mở cửa / ngoài giờ), thời gian đã chạy, lần đồng bộ API gần nhất, lần chụp tới, số ảnh và sự kiện hôm nay, dung lượng dữ liệu; mỗi camera một thẻ: online/offline, ảnh gần nhất (bấm để xem lớn), lần chụp gần nhất và tới, Chụp ngay, Mở thư mục ảnh, bật/tắt theo dõi |
| Thư viện ảnh | Lọc theo ngày, camera, khung giờ; ảnh tải dần khi cuộn; xem ảnh gốc, mở trong Finder |
| Video thẻ nhớ | Tải video lịch sử theo khoảng giờ, xem các file đã tải và mở thư mục trong Finder |
| Hoạt động | Kết nối camera, kết quả chụp, lỗi API và thử lại, vòng đời giám sát; lọc theo mức độ và nhóm; Mở thư mục log |
| Settings | Chung (thư mục dữ liệu, số ngày lưu, khởi động), Lịch chụp (giờ mở cửa, chu kỳ từng camera), Camera, Thông báo (macOS, Telegram), Kết nối (kiểm tra kết nối EZVIZ) |

### Video thẻ nhớ

1. Cài ffmpeg và ffprobe trên Mac bằng `brew install ffmpeg` nếu chưa có.
2. Mở **Video thẻ nhớ**, chọn camera, ngày và khoảng giờ Việt Nam trong cùng ngày. Bấm **Tải video thẻ nhớ**. Có thể tải ngay cả khi giám sát đã dừng.
3. Giữ Mac thức trong lúc tải. Thời gian tải thường gần bằng độ dài video. Mỗi file chứa tối đa 5 phút theo yêu cầu cộng vài giây đệm. Với khoảng dài hơn, app hiển thị dự toán trước khi tải.
4. Bấm **Xem** để phát file hoặc biểu tượng thư mục để hiện trong Finder. Nếu hủy hoặc gián đoạn, chọn lại cùng khoảng giờ để tải những phần còn thiếu.

Các file MP4 không tiếng ở `data/playback/<camera>/YYYY-MM-DD/` được giữ cho tới khi xóa thủ công. Tên file ghi khoảng giờ yêu cầu. Khi đối chiếu nhiều đoạn, xem đồng hồ trong hình để tránh đếm trùng. Cấu hình cắt clip sự kiện tự động không ảnh hưởng đến chức năng này.

### Ảnh định kỳ

Trong giờ mở cửa (mặc định 06:00–12:00, Asia/Ho_Chi_Minh) app chụp ảnh từng camera theo chu kỳ riêng: mặc định camera cửa 60 giây, camera khác 15 phút, tối thiểu 30 giây. Mỗi ảnh lưu ở `data/snapshots/<camera>/YYYY-MM-DD_HH-MM-SS.jpg` kèm một dòng `type: "scheduled"` trong `events.jsonl`. Ảnh **Chụp ngay** cũng ghi `type: "scheduled"` nhưng `source: "manual"`.

Camera offline, đĩa còn dưới `min_free_gb`, lỗi tải ảnh: lượt đó bỏ qua và ghi vào Hoạt động. Bị EZVIZ giới hạn lượt gọi: giãn chu kỳ. Mac ngủ dậy: không chụp bù dồn dập, lịch chạy tiếp từ thời điểm thức dậy.

### Phân tích hôm nay (Codex)

Nút **Phân tích hôm nay** (biểu tượng ✨ tím) trên thanh công cụ gửi một lời nhắn tiếng Việt vào một thread Codex có sẵn, nhờ Codex đọc `data/` và lập báo cáo khách của ngày hôm nay (giờ Việt Nam). Kết quả xem trong Codex, app chỉ báo đã gửi được hay chưa. Nút dùng được cả khi giám sát đang dừng và không làm gián đoạn giám sát.

Thiết lập một lần trong **Settings → Codex**:

1. Bật **Bật tích hợp Codex**.
2. Đường dẫn Codex CLI: để trống để app tự tìm (`/Applications/ChatGPT.app/…/codex`, `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, `~/.local/bin/codex`, rồi `PATH`), hoặc bấm **Chọn…**.
3. **Codex Thread ID**: UUID hoặc tên chính xác của thread trong Codex. Chỉ lưu trên máy này (UserDefaults), không nằm trong code hay Git.
4. Bấm **Kiểm tra kết nối**: kiểm tra CLI có lệnh `codex queue`, đã đăng nhập Codex và thread tồn tại. Bước này không gửi tin nào.

Mỗi lần bấm, app kiểm tra lại các điều trên, thư mục dữ liệu và việc hôm nay đã có ảnh, clip, video hay sự kiện, rồi chạy `codex queue --thread <id> --message <lời nhắn> --resume` (mỗi đối số riêng, không qua shell). Có ba kết quả, đều được ghi vào **Hoạt động** (nhóm Codex):

| Kết quả | Ý nghĩa |
|---------|---------|
| Đã gửi yêu cầu phân tích đến Codex. | Lời nhắn đã vào thread; Codex bắt đầu trả lời khi thread chạy. |
| Đã xếp yêu cầu… nhưng Codex chưa tự chạy tiếp | CLI không resume được thread (vẫn thoát mã 0). Mở Codex và tiếp tục thread đó. |
| Không thể gửi yêu cầu đến Codex. | Lời nhắn không vào thread; xem chi tiết lỗi đã làm sạch. |

Lời nhắn chỉ có hướng dẫn phân tích, ngày và đường dẫn thư mục dữ liệu: không có appKey, token Telegram hay nội dung `.env`, không đính kèm ảnh hay video. App không bao giờ tự gửi theo lịch.

## Bảo mật

- appKey/appSecret không bao giờ hiện trong app: Settings chỉ ghi "Đã đặt" và 4 ký tự cuối của appKey.
- Token bot Telegram nhập trong ô ẩn, gửi cho backend qua stdin (không qua tham số dòng lệnh) và chỉ được ghi vào `.env` (quyền 0600).
- App không đổi cài đặt mã hoá hay cảnh báo của camera. Camera đang mã hoá chỉ được đánh dấu để bạn tự tắt trong app EZVIZ.

## Gỡ lỗi

| Hiện tượng | Cách xử lý |
|------------|------------|
| Báo "LaunchAgent cũ đang chạy giám sát" | Bấm Chuyển đổi ở đầu cửa sổ. |
| Báo `locked` | Một tiến trình khác đang giám sát: kiểm tra `pgrep -fl ezviz_monitor`, dừng nó, hoặc chuyển đổi LaunchAgent. |
| "Không tìm thấy Python" | Dùng bản app đóng gói bằng `build_app.sh`, hoặc chạy `uv sync` trong thư mục dự án. |
| Backend dừng bất thường | Xem trang Hoạt động và log ở `~/Library/Logs/ezviz-monitor/` (nút Mở log). |
| Chụp ngay báo "proxy … chặn máy chủ ảnh EZVIZ" hoặc `CERTIFICATE_VERIFY_FAILED` | Backend dùng proxy trong biến `HTTPS_PROXY` nếu có. App mở từ Finder/Dock không có biến này; nếu mở bằng `open` từ terminal có đặt proxy thì app thừa hưởng nó. Mở lại app từ Dock, hoặc dùng mạng không chặn cổng 8444 của `*.ezvizlife.com`. |
| Không thấy app trong Mục đăng nhập | Settings → Chung → bật lại; nếu macOS cần duyệt, bấm Mở Cài đặt. |
