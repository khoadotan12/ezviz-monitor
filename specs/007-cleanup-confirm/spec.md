# Feature Specification: Hỏi trước khi dọn dữ liệu cũ

**Feature Branch**: `feat/007-cleanup-confirm`
**Created**: 2026-12-23
**Status**: Implemented
**Input**: "thêm giùm tao popup confirm khi dọn data cũ vào đầu ngày đi, nếu cancel thì ko làm gì và ngày mai hỏi lại"

## User Story — Đồng ý mới xoá (P1)

1. **Given** sang ngày N và còn ảnh hoặc video ngày N-4, **When** app đang giám sát, **Then** hộp thoại ghi ngày, số ảnh, số video, dung lượng; chưa file nào bị xoá.
2. **When** bấm Xoá, **Then** chỉ các file đã liệt kê bị xoá.
3. **When** bấm Huỷ, **Then** không gì bị xoá, trong ngày không hỏi lại (kể cả khi mở lại app); hôm sau hỏi lại ngày đó cùng ngày N-4 mới.
4. **Given** không ai trả lời, **Then** không gì bị xoá; app vẫn thoát được; sang ngày mới hộp thoại được thay bằng danh sách mới.
5. **Given** cửa sổ chính đang đóng, **Then** app mở lại cửa sổ để hiện hộp thoại, không cướp bàn phím của app khác.

## Requirements

- **FR-701**: Backend không tự xoá dữ liệu trong lúc giám sát. Nó gửi `cleanup_prompt` trong `state` và chỉ xoá khi nhận lệnh `cleanup` với `confirm: true` và đúng id đang chờ.
- **FR-702**: Dòng `events.jsonl` và clip quá `retention_days` nằm trong cùng hộp thoại.
- **FR-703**: Ngày bị hoãn được hỏi lại hôm sau. *(Từ 008: mỗi lần hỏi gồm mọi ngày còn file từ N-4 trở về trước, xem specs/008-cleanup-older-days/.)*
- **FR-704**: Return không xoá; Esc là Huỷ. Hộp thoại không cản Cmd+Q, đăng xuất, tắt máy.
- **FR-705**: Ô ở Tổng quan ghi "Ngày mai hỏi xoá", gồm cả ngày bị hoãn.

## Kiểm tra

- `tests/integration/test_daily_cleanup.py`, `CleanupPromptTests.swift`.
- `macos/scripts/smoke_app.sh`: hiện hộp thoại bằng hai ngôn ngữ, bấm Huỷ và Xoá, rồi thoát app khi hộp thoại đang mở.
