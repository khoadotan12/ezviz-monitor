# Feature Specification: Dọn luôn các ngày cũ hơn N-4

**Feature Branch**: `feat/008-cleanup-older-days`
**Created**: 2026-12-24
**Status**: Implemented
**Input**: "sao tao confirm xóa mà chỉ xóa ngày 20/12 mà ko xóa ngày 19, confirm thì xóa luôn các ngày trước chứ"

Bối cảnh: ngày 19/12 đã dọn đêm 23/12, sau đó được tải lại từ thẻ nhớ. Bản 007 chỉ hỏi ngày N-4 và ngày bị hoãn nên bỏ sót.

## User Story — Xác nhận một lần, xoá hết dữ liệu cũ (P1)

1. **Given** hôm nay 24/12, còn file ngày 01/12, 19/12, 20/12, 21/12, **When** app hỏi, **Then** hộp thoại ghi đủ 01/12, 19/12, 20/12; bấm Xoá thì cả ba ngày bị xoá, 21/12 còn nguyên.
2. **Given** ngày cũ được tải lại sau khi đã dọn, hoặc app không chạy đúng ngày tới lượt, **Then** lần hỏi kế tiếp có ngày đó.

## Requirements

- **FR-801**: Đề nghị dọn gồm mọi ngày còn ảnh hoặc video từ N-4 trở về trước, tính từ file thật; không cần nhớ ngày bị hoãn trong state DB.
- **FR-802**: Hộp thoại ghi rõ các ngày; quá 5 ngày thì ghi ngày đầu – ngày cuối và số ngày. Ô "Ngày mai hỏi xoá" đếm đủ các ngày đó.
- **FR-803**: Các quy tắc khác của 007 giữ nguyên: chỉ xoá file đã liệt kê, mỗi ngày hỏi một lần, Huỷ thì không xoá gì.
