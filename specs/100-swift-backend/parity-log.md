# Nhật ký đối chiếu

## 2026-12-27 — Bước 1 (chỉ đọc)

Bản đối chứng: 1.0.12, app đang giám sát trong giờ mở cửa.

| Kiểm tra | Kết quả |
|----------|---------|
| `status --json` trên dữ liệu thật | 104 trường giống, 0 khác; bỏ qua `ts`, `disk_free_gb`, `storage_bytes` (video đang tải về nên luôn tăng) |
| `settings get` | 39 giống, 0 khác |
| `test-connection` với tài khoản thật | 32 giống, 0 khác |
| Bản sao tĩnh của ảnh và `events.jsonl` (gồm `storage_bytes`), trong giờ và ngoài giờ | 81 giống, 0 khác ở mỗi lượt |
| Bộ mẫu cấu hình chung | 83/83 ở cả hai bản |
| Chạy với mọi thao tác ghi file bị macOS chặn (`sandbox-exec`) | `status`, `settings get` chạy bình thường → không ghi gì (SC-S05) |
| Thời gian `status` | 0,04 giây |
| File chạy bản release | 0,5 MB (mới có bước 1) |

Khác biệt cố ý:

- Mất mạng lúc `test-connection`: bản cũ in lỗi ra stderr, không có JSON; bản Swift trả `{"ok": false, "error": …}` đúng hợp đồng 002.
- Phần mô tả sau "sai cú pháp TOML:" (R2).

Chưa kiểm được: chưa chạy sau proxy; chưa thử với state DB của version cũ thật (chỉ có DB giả thiếu cột).

## 2026-12-27 — Bước 2 (giám sát, trừ video)

Bản đối chứng: 1.0.12. App thật vẫn giám sát trong lúc thử, không bị đụng tới.

| Kiểm tra | Kết quả |
|----------|---------|
| Hai bản `serve` chạy cùng lúc 75 giây, mỗi bản một thư mục riêng, camera thật; thông báo, chụp định kỳ, tải video đều tắt (FR-S09, FR-S10) | Cùng số message, cùng nhật ký, cùng câu trả lời lệnh; 2/2 bản ghi giống nhau; README cho ChatGPT giống từng byte; không lộ secret |
| Đổi chỗ: mỗi bản mở state DB do bản kia tạo | Chạy và dừng bình thường, không cảnh báo |
| `status --json`, `settings get` trên thư mục của lần chạy thử | 81 và 39 trường giống, 0 khác, ở cả hai thư mục |
| `settings set`: 25 thay đổi đúng/sai × 3 file cấu hình, so kết quả, mã thoát, từng byte `config.toml` và `.env` | 72/75 giống; 3 ca khác là cố ý (dưới đây) |
| App bị `kill -9` trong lúc stdin còn mở (SC-S07) | Backend tự thoát sau khoảng 1 giây |
| `validate-data` của bản cũ trên dữ liệu bản Swift ghi | Hợp lệ |
| `migrate-launchagent --check` | Giống nhau. Chỉ thử việc gỡ thật bằng `launchctl` giả |
| RAM lúc chạy | 16 MB, bản cũ 39 MB |
| Bảng state DB và mẫu README trong mã nguồn | `tests/unit/test_shared_schema.py` so từng dòng |

Lỗi tìm được nhờ so sánh, đã sửa: bản Swift không nhận ra tên bảng TOML có chú thích cuối dòng, nên thêm bảng lần thứ hai.

Khác biệt cố ý:

- `settings set` có token Telegram sai kèm thay đổi khác: bản cũ đã ghi `config.toml` rồi mới báo lỗi; bản Swift không ghi gì.
- Mất mạng lúc chụp ảnh: bản cũ báo cả job lỗi; bản Swift ghi "EZVIZ không chụp được ảnh: …" cho đúng camera và chụp tiếp camera kia.
- App đóng giữa lúc chờ mạng: bản Swift huỷ lời gọi sau 3 giây; sự kiện chưa lấy xong thì lần sau lấy lại.

Chưa kiểm được:

- Chụp ảnh từ camera thật và chụp định kỳ (lúc thử là giờ mở cửa, FR-S10 cấm).
- Sự kiện thật: EZVIZ không trả sự kiện nào trong 24 giờ qua, và dữ liệu thật cũng chưa có bản ghi sự kiện. Phần này mới chạy với camera giả.
- Gửi thông báo macOS và Telegram thật.
- Mac ngủ/thức thật, và chạy sau proxy.

## 2026-12-28 — Bước 3 (video) và thử thật

Bản đối chứng: 1.0.12, chạy ngầm trên dữ liệu thật trong suốt lần thử. Bản Swift chạy trong app thử có giao diện (`macos/scripts/trial_swift_app.sh`), thư mục riêng, tắt thông báo. Thử trong giờ mở cửa theo yêu cầu của người dùng (ngoại lệ của FR-S10); chỉ tải khi bản cũ không còn khung nào chờ.

| Kiểm tra | Kết quả |
|----------|---------|
| Chụp ảnh thật, định kỳ và Chụp ngay | 5/5 ảnh (C6N 3, H3C 2), 768×432 |
| Tự tải khung 07:30–08:00, hai camera (`scripts/compare_playback.py`) | Phủ 1800/1800 giây ở cả hai bản, cả hai camera (SC-S04) |
| Tổng thời lượng | C6N 1871,2 giây so với 1879,9; H3C 1868,4 so với 1880,6 (ít hơn 0,5% và 0,6%). Bản cũ có thêm 2 file ở mỗi camera do ghép đoạn, mỗi file kèm vài giây chồng ở hai đầu |
| Giải mã hết 12 file mới | Không lỗi |
| Hình ở phút thứ 2 của đoạn 07:45, hai bản | Giống từng điểm ảnh (SSIM 1,0) ở cả hai camera |
| Thời gian tải cả khung | 6 phút 18 giây cho hai camera |
| Bản cũ trong lúc đó | Đủ 10/10 ảnh định kỳ, không cảnh báo |
| Thoát app thử | Hết tiến trình sau khoảng 1 giây (SC-S07); mở lại chạy bình thường, không tải lại |
| Dung lượng app chỉ có Swift | 6,5 MB, bản cũ 98 MB (SC-S06) |

Khác biệt cố ý:

- Clip: bản Swift tự lấy video rồi mới đưa file cho ffmpeg, nên địa chỉ có chữ ký không nằm trong tham số lệnh (FR-S06). Chỉ dùng FLV, không thử HLS; `keep_source` lưu `.source.flv`.
- Clip được cắt ngoài vòng giám sát, nên không làm trễ lượt chụp ảnh.

Chưa kiểm được: mất mạng và Mac ngủ giữa lúc tải thật (mới có test giả lập); clip với camera thật (đang tắt trong cấu hình); sự kiện thật; thông báo macOS và Telegram thật; tải tay bằng nút trên giao diện.

## 2026-12-28 — Bắt đầu giai đoạn B

- 10:50:38 app chuyển sang bản Swift trên dữ liệu thật; bản 1.0.12, cấu hình và state DB đã cất ở `~/Library/Application Support/ezviz-monitor-1.0.12-backup`. 1.034 ảnh và video cũ giữ nguyên từng file; hàng đợi cũ được nhận tiếp, không khung nào tải lại.
- Khung 10:30–11:00 do bản Swift tự tải, bản Python tải lại qua lịch FR-S18: cả hai camera có hình 1800/1800 giây ở cả hai bản, không file hỏng. Bản Swift lưu 6 file mỗi camera; bản Python 7 file (C6N) và 12 file (H3C) do bị ngắt luồng.
- Phép so ban đầu báo H3C chưa đạt vì cộng cả phần chồng ở chỗ nối file của bản Python (1.893 so với 1.868 giây). Đã sửa SC-S04 và công cụ để đo số giây có hình thật. Kiểm tra lại bằng file thiếu 10 giây và file nhảy hình 12 giây: công cụ vẫn báo chưa đạt.
