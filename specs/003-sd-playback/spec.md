# 003 · Tải video lịch sử từ thẻ nhớ

Người dùng mở Mac sau giờ mở cửa vẫn có thể tải video đã ghi trên thẻ theo giờ Việt Nam. Chọn camera đang bật, ngày, giờ bắt đầu và kết thúc trong cùng ngày. Video tải thủ công độc lập với giám sát, lịch chụp, danh sách cảnh báo và tùy chọn cắt clip hằng ngày. Không tự tải cả buổi, không sửa thiết lập camera.

## Luồng xử lý

1. SwiftUI giữ lựa chọn và tiến độ khi chuyển màn hình. Với yêu cầu dài hơn 5 phút, app hiển thị ước tính thời gian và lưu lượng trước khi tải.
2. BackendProcess khởi chạy Python đóng gói với `-m ezviz_monitor.playback CAMERA YYYY-MM-DD HH:MM:SS HH:MM:SS --ipc`. Tiến trình con đọc cấu hình project và phiên EZVIZ, chỉ làm mới token trong bộ nhớ. Không giữ khóa giám sát.
3. Mỗi dòng JSON trả về có `type=playback`, `phase` (running, partial, segment, gap, done, cancelled, error), `progress` từ 0 tới 1 và `message`. Tiến độ tính theo thời lượng đã xử lý, kể cả đoạn báo thiếu. Hủy, đổi project hoặc thoát app sẽ đóng pipe. Đóng cửa sổ vẫn tiếp tục tải.
4. Mỗi đoạn tối đa 300 giây. Yêu cầu phát lại thẻ qua HTTPS FLV với type=2, protocol=4, quality=1, supportH265=1. Không truyền URL có chữ ký qua dòng lệnh. Luồng có thể vẫn mở sau khi hết hình. Chỉ lưu các tag FLV nguyên vẹn, bỏ qua timestamp của gói cấu hình codec khi tính thời lượng và phát hiện gián đoạn. Có khoảng đệm cho sai lệch khung hình khóa.
5. Mỗi lần tải dùng tối đa 8 luồng tùy số đoạn và dung lượng trống. Mở lần lượt đến khi nhận được HTTP headers rồi đọc các luồng song song. Nếu quá hạn khi mở luồng hoặc máy chủ trả HTTP 503, giảm giới hạn xuống số luồng đang hoạt động, tối thiểu 1. Yêu cầu `playbackSpeed=4` cho FLV thẻ nhớ. Nếu EZVIZ trả 10001 thì thử 2, rồi tốc độ mặc định bằng cách bỏ tham số. Giữ tốc độ đã chấp nhận cho các đoạn tiếp theo trong cùng lần tải. Tiến độ tổng tính theo thời lượng của từng đoạn dù hoàn tất khác thứ tự.
6. Chạy tối đa hai tiến trình ffmpeg để xuất MP4 H.264 720p tối đa, 12 fps, không tiếng, giữ thời lượng gốc. ffprobe kiểm tra thời lượng trước khi công bố file. Thư mục tạm nằm trên cùng ổ đĩa, không công bố file lỗi. Khi luồng bị đứt hoặc mốc hình nhảy quá 2 giây, lưu riêng từng phần liên tục giải mã được. Giới hạn thời lượng xuất để tránh lặp hình qua khoảng thiếu. Mỗi phần thiếu được thử lại tối đa 3 lần sau lượt đầu, chờ lần lượt 1, 2 và 4 giây. Nếu vẫn thiếu, báo gap và tiếp tục các đoạn sau, kể cả khi nhiều đoạn liền nhau thất bại. Chọn lại cùng khoảng giờ để tiếp tục từ phần thiếu, giữ nguyên MP4 đã lưu.
7. Đường dẫn `data/playback/<camera>/YYYY-MM-DD/<camera>_YYYYMMDD_HHMMSS-HHMMSS.mp4`. Tên thể hiện giờ yêu cầu. File có hậu tố `_partial` ghi khoảng giờ ước tính đã lấy được và có nhãn “Một phần”. Mẫu nhập thủ công có thể có hậu tố `_sample`. Không tạo báo động, không thêm vào events.jsonl hoặc coverage của job hằng ngày. Không tự xóa theo retention. Thời lượng đủ chưa chứng minh hình ảnh trùng giờ tuyệt đối. Dùng đồng hồ trên hình để đối chiếu, tránh tính trùng.

## Kiểm tra khi review

- Chạy pytest và swift test. Kiểm tra chọn ngày giờ Việt Nam, file mẫu, lỗi camera, tải lại, hủy giữa chừng, mất kết nối và giới hạn dung lượng.
- Trên Mac có ffmpeg và ffprobe, thử camera cửa và camera ngoài, mở video bằng nút Xem, kiểm tra đồng hồ trên hình ở hai đầu. Chạy khi giám sát đang dừng và đang chạy.
- Kiểm tra tải hai đoạn liền nhau, bấm Hủy tải, tải lại cùng khoảng giờ. Khi Quit không còn worker hay ffmpeg. Không đưa video, cấu hình riêng hoặc log chứa URL vào Git.
