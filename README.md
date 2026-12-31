# EZVIZ Monitor

Tool chạy nền trên macOS, thu thập dữ liệu từ camera EZVIZ qua EZVIZ Open Platform (cloud) và lưu thành một thư mục để đưa cho ChatGPT phân tích: đếm khách vào quán buổi sáng, xem lại các bất thường ngoài giờ.

> **Trạng thái**: có app macOS **EZVIZ Monitor** (SwiftUI, icon trên Dock) quản lý giám sát, ảnh định kỳ trong giờ mở cửa, thư viện ảnh và nhật ký hoạt động. Từ 1.1.0 app dùng backend viết bằng Swift; bản Python còn trong mã nguồn cho dòng lệnh, gỡ lỗi và đối chiếu. Đã có job buổi sáng (bản ghi `coverage`, tin tổng kết, cắt clip khi có người) và kiểm tra thẻ nhớ, ổ đĩa. Riêng clip đang tắt vì chưa lấy được video phát lại từ thẻ nhớ (xem Rủi ro đã biết).

## Tool làm gì

- Chạy khi Mac mở: tự khởi động lúc đăng nhập, không cần máy chạy 24/7. Camera vẫn tự ghi hình 24/7 vào thẻ nhớ.
- **06:00–13:30 (giờ mở cửa)**: lưu mọi lần phát hiện người, ảnh định kỳ (C6N 60 giây, H3C 5 phút) và tự tải video thẻ nhớ theo từng khung 30 phút, để ChatGPT đếm khách. Mỗi khung tải xong gửi **1** tin "Đã tải xong video 08:00–08:30 · C6N 6/6 · H3C 6/6" (hoặc báo khoảng còn thiếu).
- **Ngày nghỉ**: đặt trong app (nút **Hôm nay nghỉ** hoặc lịch trong Settings) thì cả ngày không tự chụp ảnh, không tự tải video; video và ảnh tự chụp ngày đó có trước khi đặt nghỉ bị xoá sau giờ đóng cửa. ChatGPT được yêu cầu ghi "quán đóng cửa" cho ngày đó trong báo cáo.
- **Ngoài giờ**: camera mất kết nối, thẻ nhớ lỗi hoặc không có thẻ, lỗi đăng nhập EZVIZ thì báo ngay qua thông báo macOS và Telegram. Phát hiện người/chuyển động vẫn được lưu (đánh dấu bất thường) nhưng **không** gửi thông báo.
- Ảnh trong `snapshots/` và video trong `playback/` được dọn mỗi ngày một lần, sau khi bạn đồng ý trong app: hôm nay là ngày N thì hỏi xoá ngày N-4 và mọi ngày cũ hơn; `events.jsonl` và clip giữ 30 ngày.
- Mở Mac sau một thời gian tắt hoặc ngủ: tool kéo về các sự kiện đã bỏ lỡ và gửi 1 tin tổng hợp.
- Tool **không** tự phân tích ảnh. Phần phân tích do ChatGPT làm.

## Dữ liệu đầu ra

```
data/
├── README_for_ChatGPT.md   # hướng dẫn ChatGPT cách đọc dữ liệu
├── events.jsonl            # mỗi dòng là metadata của một ảnh, clip hoặc sự kiện
├── snapshots/<camera>/YYYY-MM-DD_HH-MM-SS.jpg
└── clips/<camera>/YYYY-MM-DD_HH-MM-SS.mp4
```

Muốn phân tích thì kéo `README_for_ChatGPT.md`, `events.jsonl` và ảnh hoặc clip của ngày cần xem vào ChatGPT. Chi tiết ở [contracts/data-folder.md](specs/001-ezviz-monitor-export/contracts/data-folder.md).

## Yêu cầu

- macOS và `ffmpeg` (`brew install ffmpeg`). App chạy hằng ngày không cần Python. Chỉ các lệnh ở mục Dòng lệnh, gồm `setup` để tạo cấu hình lần đầu, mới cần [uv](https://docs.astral.sh/uv/) (Python 3.11).
- Tài khoản developer EZVIZ Open Platform (appKey/appSecret), đăng ký bằng chính tài khoản EZVIZ đang quản lý camera.
- Một bot Telegram để nhận thông báo.
- Các camera được theo dõi phải tắt mã hoá video.

## App macOS

```bash
macos/scripts/build_app.sh
```

Lệnh trên tạo `build/EZVIZ Monitor.app` (kèm backend Swift, khoảng 7 MB). Kéo vào Applications rồi mở, chọn thư mục dự án có `config.toml` và `.env`. Build, cài đặt, chuyển từ LaunchAgent cũ và gỡ lỗi: [docs/macos-app.md](docs/macos-app.md).

## Dòng lệnh (phát triển, gỡ lỗi)

```bash
uv sync
cp .env.example .env              # điền appKey/appSecret và thông tin bot Telegram
uv run ezviz-monitor setup        # chọn camera, chọn camera cửa, gửi tin thử
uv run ezviz-monitor status       # tiến trình, camera, thẻ nhớ, số liệu hôm nay, tiến độ clip
uv run ezviz-monitor validate-data   # kiểm tra events.jsonl và file ảnh/clip
uv run ezviz-monitor clips --date 2026-12-15   # cắt lại clip của một ngày
uv run ezviz-monitor probe-playback --camera C6N --minutes 1   # thử lấy video từ thẻ nhớ
```

Mỗi buổi sáng, sau giờ mở cửa 15 phút, tool cắt clip quanh các lần phát hiện người (nếu bật), ghi bản `coverage` cho biết dữ liệu ngày đó thiếu ở đâu, rồi gửi 1 tin tổng kết. Thẻ nhớ được kiểm tra lúc khởi động và mỗi 6 giờ; ổ đĩa Mac sắp đầy thì báo tối đa 1 tin mỗi ngày.

Danh sách lệnh đầy đủ ở [contracts/cli.md](specs/001-ezviz-monitor-export/contracts/cli.md). Các bước kiểm chứng ở [quickstart.md](specs/001-ezviz-monitor-export/quickstart.md).

## Bảo mật

- Secret (appKey, appSecret, mã xác minh camera, bot token và chat ID Telegram) chỉ nằm trong `.env`. Không commit, không ghi vào log, thông báo hay `data/`.
- `.env`, `config.toml` và `data/` đã có trong `.gitignore`.

## Tài liệu thiết kế

Dự án làm theo quy trình [Spec Kit](https://github.com/github/spec-kit): specify → clarify → plan → tasks → analyze → implement.

| File | Nội dung |
|------|----------|
| [spec.md](specs/001-ezviz-monitor-export/spec.md) | User story, yêu cầu (FR), tiêu chí thành công (SC) |
| [plan.md](specs/001-ezviz-monitor-export/plan.md) | Công nghệ, cấu trúc thư mục, thứ tự làm |
| [research.md](specs/001-ezviz-monitor-export/research.md) | API EZVIZ, các quyết định kỹ thuật, Spike S0 |
| [data-model.md](specs/001-ezviz-monitor-export/data-model.md) | Cấu hình, state DB, metadata, thuật toán cửa sổ clip |
| [contracts/](specs/001-ezviz-monitor-export/contracts/) | Lệnh CLI, cấu hình, thư mục dữ liệu, thông báo, schema `events.jsonl` |
| [tasks.md](specs/001-ezviz-monitor-export/tasks.md) | Danh sách task theo user story |
| [specs/002-macos-app/](specs/002-macos-app/) | App macOS: spec, plan, giao thức app ↔ backend ([ipc.md](specs/002-macos-app/contracts/ipc.md)), tasks |
| [003 · Video thẻ nhớ](specs/003-sd-playback/spec.md) | Tải video theo giờ từ thẻ, giao thức và kiểm thử |
| [specs/004-codex-analysis/](specs/004-codex-analysis/) | Nút Phân tích hôm nay qua Codex (đã gỡ ở 005) |
| [specs/006-ui-language/](specs/006-ui-language/) | Giao diện tiếng Anh và chọn ngôn ngữ |
| [specs/007-cleanup-confirm/](specs/007-cleanup-confirm/) | Hỏi trước khi dọn dữ liệu cũ |

## Rủi ro đã biết

- **Video thẻ nhớ** tải thủ công qua FLV với hỗ trợ H.265, cần ffmpeg và ffprobe. Mỗi lần bấm tải, app chia video thành các đoạn tối đa 5 phút, tải song song tối đa 8 đoạn và thử lần lượt 4×, 2× rồi 1× tùy camera. App tự giảm số luồng nếu camera bận. Video MP4 giữ tốc độ phát bình thường. Khi luồng bị đứt, app giữ phần đọc được thành các MP4 có nhãn “Một phần”, thử lại phần thiếu tối đa 3 lần rồi bỏ qua và tiếp tục tải. Chọn lại cùng khoảng giờ để tải bù các khoảng thiếu. Mốc giờ trong tên file có thể lệch vài giây so với đồng hồ trên hình. Cắt clip tự động theo sự kiện và lệnh probe-playback cũ dùng luồng riêng, vẫn để `clips.enabled = false`.
- API EZVIZ không cho biết dung lượng thẻ nhớ, và chỉ giữ sự kiện trong 7 ngày.
- Gói developer miễn phí của EZVIZ có giới hạn về thời hạn, số thiết bị và băng thông (xem research.md, mục R8).
