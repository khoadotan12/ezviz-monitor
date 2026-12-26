# Feature Specification: Ngày quán nghỉ

**Feature Branch**: `feat/010-closed-days`
**Created**: 2026-12-26
**Status**: Implemented
**Input**: "tao cần thêm feature cho phép chọn ngày đóng cửa, khi đó sẽ ko auto chụp ảnh, download nữa" · "vd như hôm nay quán đóng cửa thì mở app lên sẽ ko cần tự tải video hay capture" · "nếu hôm nay nghỉ mà sau 13h30 chưa bấm nút mở cửa thì xóa hết clip đã tải đi"

## User Stories

### US1 — Hôm nay nghỉ (P1)

1. **Given** đang trong giờ mở cửa, **When** bấm **Hôm nay nghỉ** ở Tổng quan và xác nhận, **Then** app ngừng chụp định kỳ, dừng lượt video đang tải và không tải khung nào của hôm nay, kể cả các khung trước lúc bấm.
2. **Given** hôm nay là ngày nghỉ, **When** thoát rồi mở lại app, **Then** app vẫn không tự chụp, không tự tải.
3. **Given** đã bấm nhầm, **When** bấm **Mở cửa lại**, **Then** app chụp tiếp và tải bù các khung đã qua của hôm nay.

4. **Given** đặt nghỉ lúc 09:00 khi đã tải vài video, **When** tới 13:30 vẫn chưa bấm Mở cửa lại, **Then** app xoá các video đó; ảnh và video tải tay sau 09:00 còn nguyên.
5. **Given** đã qua 13:30, **When** đặt hôm nay nghỉ, **Then** hộp thoại báo sẽ xoá ngay bao nhiêu video, xác nhận thì app xoá.

### US2 — Đặt lịch nghỉ trước (P1)

1. **Given** Settings → Lịch chụp → Ngày nghỉ, **When** thêm 01/01–03/01, **Then** ba ngày đó app không tự chụp, không tự tải; Tổng quan ghi "Sắp nghỉ: 01/01 – 03/01"; bỏ được từng khoảng.

## Requirements

- **FR-1001**: Ngày nghỉ tính theo cả ngày và lưu trong state DB. Đổi là có hiệu lực ngay, không khởi động lại giám sát.
- **FR-1002**: Ngày nghỉ được coi là ngoài giờ suốt cả ngày: vẫn lưu sự kiện, ảnh kèm sự kiện và cảnh báo như ngoài giờ. Chụp ngay và tải tay vẫn dùng được.
- **FR-1003**: Trong ngày nghỉ không có lượt tự tải nào. Khung dở của ngày mở cửa trước đó nằm chờ tới ngày mở cửa kế tiếp, trong hạn giữ video.
- **FR-1004**: "Lần chụp tới" và lượt tải tới bỏ qua các ngày nghỉ.
- **FR-1005**: Bản ghi `coverage` của ngày nghỉ có `store_closed: true` và không liệt kê khoảng thiếu; `README_for_ChatGPT.md` ghi các ngày nghỉ (30 ngày qua và sắp tới).
- **FR-1006**: Chỉ đổi được hôm nay và các ngày trong vòng một năm tới. Một ngày sai thì cả yêu cầu bị từ chối.

- **FR-1007**: Từ giờ đóng cửa của ngày nghỉ, app xoá một lần video trong `data/playback` của ngày đó đã lưu trước lúc đặt nghỉ. Không hỏi thêm: hộp thoại đặt nghỉ đã báo trước. App không chạy lúc đó thì xoá ở lần chạy sau. Còn lượt tải chưa dừng hẳn thì chờ.
- **FR-1008**: Không xoá ảnh, clip, `events.jsonl`, video tải tay sau lúc đặt nghỉ, file tên lạ hay thư mục đang tải. Mở cửa lại trong ngày thì tải lại được từ thẻ nhớ.

## Ngoài phạm vi

- Ngày nghỉ cố định hằng tuần; đóng cửa sớm một phần ngày.
- Thông báo khi có người vào quán trong ngày nghỉ (phát hiện người vẫn không gửi thông báo, theo 005 §5).
