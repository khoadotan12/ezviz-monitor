# Feature Specification: Xoá ảnh ngày nghỉ, ghi ngày nghỉ vào báo cáo

**Feature Branch**: `feat/012-closed-day-photos`
**Created**: 2026-12-27
**Status**: Implemented
**Input**: "xóa hết clip sao photo còn để vậy" · "làm sao cho chatgpt biết khi nó lập báo cáo nếu ngày đó đóng cửa thì export ra có dòng thông tin đó"

## User Stories

### US1 — Ngày nghỉ không để lại ảnh tự chụp

1. **Given** app đã tự chụp vài ảnh rồi mới đặt nghỉ, **When** tới giờ đóng cửa vẫn là ngày nghỉ (hoặc đặt nghỉ sau giờ đóng cửa), **Then** app xoá các ảnh đó cùng lúc với video.
2. **Given** ngày nghỉ đã dọn video bằng bản 010, **When** chạy bản này, **Then** app dọn nốt ảnh tự chụp của ngày đó.

### US2 — Báo cáo ghi rõ ngày đóng cửa

1. **Given** ngày 26/12 là ngày nghỉ, **When** ChatGPT lập báo cáo từ thư mục dữ liệu, **Then** dữ liệu có sẵn câu "Ngày 26/12/2026 quán đóng cửa, không thống kê khách." và README yêu cầu báo cáo phải có dòng đó.

## Requirements

- **FR-1201**: Mở rộng FR-1007: xoá cả ảnh định kỳ (`type: scheduled`, `source: live`) chụp trước lúc đặt nghỉ. Thay FR-1008 ở phần ảnh: vẫn giữ ảnh Chụp ngay và ảnh kèm sự kiện.
- **FR-1202**: Ảnh đã xoá thì ghi thêm một dòng cùng `id` với `image: null`, `image_status: "missing"`, để `events.jsonl` không trỏ tới file không còn.
- **FR-1203**: Dọn xong thì ghi lại `coverage` của ngày đó.
- **FR-1204**: `coverage` của ngày nghỉ có `note` là câu ghi vào báo cáo. README cho ChatGPT bắt buộc báo cáo có dòng này, kể cả báo cáo nhiều ngày.
