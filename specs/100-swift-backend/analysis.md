# Kết quả speckit-analyze — 2026-12-27

Soát spec, plan, tasks, data-model của 100 và đối chiếu với spec 001–012, `CLAUDE.md`, mã 1.0.12. Constitution là template trống nên không có vi phạm CRITICAL.

| ID | Mức | Xung đột | Cách xử lý |
|----|-----|----------|------------|
| X1 | HIGH | Chạy thử phải dùng thư mục riêng và không chụp định kỳ, nhưng tiêu chí lại đòi 95% lượt chụp trong 3 ngày | Tách giai đoạn A (song song, thư mục riêng) và B (thay thật, có sao lưu): FR-S09, S10, S17, SC-S03, SC-S05 |
| X2 | HIGH | Spec bỏ mọi lệnh LaunchAgent, nhưng app đang gọi `migrate-launchagent` (002 FR-108) và hợp đồng 100 có lệnh này | Lệnh nào app gọi thì phải chuyển: FR-S16, thêm task |
| X3 | HIGH | 002 D3 cấm viết lại kiểm tra cấu hình bằng Swift | Thay quyết định; chống lệch bằng bộ mẫu chung cho cả hai bản |
| X4 | HIGH | 002 D5 và FR-117 bắt đóng gói Python, giữ mọi lệnh CLI; 100 muốn giảm 70% dung lượng | Hiệu lực tới hết bước 3; ghi rõ trong plan |
| X5 | HIGH | Quay lại 1.0.x sẽ hỏng nếu bản mới đổi cấu trúc state DB | FR-S01 cấm đổi cấu trúc tới hết 1.1.x |
| X6 | MEDIUM | Plan dùng UserNotifications, tiến trình con không có bundle riêng nên không dùng được | Giữ `osascript` (R9) |
| X7 | MEDIUM | "Giao diện không đổi" nhưng cần công tắc chọn backend | Công tắc ẩn, không có trên giao diện |
| X8 | MEDIUM | `CLAUDE.md`: mỗi lần merge tăng số cuối; bạn muốn 1.1.0 | Merge một lần, lên thẳng 1.1.0 |
| X9 | MEDIUM | Test bản tiếng Anh của 006 chỉ đọc mã Python | Thêm test cho câu của bản Swift |
| X10 | MEDIUM | Lệnh tải tay của 003 ghi cứng `-m ezviz_monitor.playback` | Đưa vào task chọn backend |
| X11 | MEDIUM | Việc cập nhật `config.toml` một lần của 005 chưa có task | Gộp vào task `settings set` |
| X12 | MEDIUM | FR-S01, S03, S05, S14, S16, SC-S01, SC-S05 chưa có task | Đã gắn |
| X13 | LOW | `contracts/config.md` của 001 còn ghi đóng cửa 12:00 | Bản đang chạy là chuẩn (R7) |
| X14 | LOW | Spec Kit sẽ đánh số feature kế tiếp là 101 | Ghi rõ: 1.0.x tiếp tục từ 013 |
