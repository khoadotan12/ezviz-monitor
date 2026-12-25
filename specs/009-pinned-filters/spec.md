# Feature Specification: Thanh chọn ngày giờ luôn nằm trên cùng

**Feature Branch**: `feat/009-pinned-filters`
**Created**: 2026-12-25
**Status**: Implemented
**Input**: "layout chỗ photo library với SD card video, phần header chọn ngày giờ ko stick top, nếu empty data thì nó bị align xuống center, fix nó cố định trên top đi"

## Requirements

- **FR-901**: Ở Thư viện ảnh, Video thẻ nhớ và Hoạt động, thanh chọn nằm sát dưới tiêu đề, cùng một chỗ dù có hay không có dữ liệu.
- **FR-902**: Thông báo "không có dữ liệu" nằm giữa phần còn lại của cửa sổ.

## Kiểm tra

- `EZVIZ_SMOKE_EMPTY=1 macos/scripts/smoke_app.sh`, xem ảnh `en-gallery-screen.png`, `en-playback-screen.png`.
