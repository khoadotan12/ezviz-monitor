# Feature Specification: Giao diện tiếng Anh và chọn ngôn ngữ

**Feature Branch**: `feat/006-ui-language`
**Created**: 2026-12-22
**Status**: Implemented
**Input**: "Update thêm text tiếng Anh cho UI và chỗ setting để chọn language"

## User Story — Chọn ngôn ngữ giao diện (P1)

1. **Given** app chưa từng chọn ngôn ngữ, **Then** giao diện là tiếng Việt như trước.
2. **Given** đang giám sát, **When** chọn English trong Settings → Chung, **Then** mọi màn hình đổi ngay, giám sát không bị ngắt, nhật ký đã có cũng hiện bằng tiếng Anh.
3. **Given** đã chọn English, **When** mở lại app, **Then** app và thanh menu macOS là tiếng Anh.
4. **Given** chưa chọn thư mục dự án, **Then** màn hình đầu tiên cũng có ô chọn ngôn ngữ.

## Requirements

- **FR-601**: Settings → Chung có ô chọn Tiếng Việt / English; nhãn viết cả hai thứ tiếng. Lưu trong UserDefaults của app, không ghi vào `config.toml`.
- **FR-602**: Chữ cố định trong app viết bằng `L("tiếng Việt", "English")`, đủ hai bản ở cùng một chỗ.
- **FR-603**: Câu do backend gửi (nhật ký, lỗi, tiến độ) giữ nguyên tiếng Việt và được dịch lúc hiển thị theo `MessageCatalog.swift`. Câu không có trong bảng thì hiện nguyên văn.
- **FR-604**: Tin Telegram, thông báo macOS, file log, CLI và README cho ChatGPT vẫn là tiếng Việt.
- **FR-605**: Cả hai ngôn ngữ dùng giờ 24h và thứ tự ngày/tháng.

## Kiểm tra

- `tests/unit/test_ui_messages.py`: câu trong log, exception và tiến độ của backend phải có trong bảng dịch.
- `LanguageTests.swift`: đổi ngôn ngữ, câu lồng nhau, câu ghép, bảng dịch không sót chữ Việt.
- `macos/scripts/smoke_app.sh`: đổi sang tiếng Anh khi app đang chạy, chụp từng màn hình và từng tab Settings. `EZVIZ_SMOKE_LANGUAGE=en` để mở sẵn bằng tiếng Anh.
