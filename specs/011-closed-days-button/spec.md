# Feature Specification: Nút đặt lịch nghỉ ở Tổng quan

**Feature Branch**: `feat/011-closed-days-button`
**Created**: 2026-12-26
**Status**: Implemented
**Input**: "ủa chọn ngày nghỉ trước đâu" · "Thêm nút"

## User Story

1. **Given** đang ở Tổng quan, **When** bấm **Đặt lịch nghỉ…**, **Then** mở bảng chọn từ ngày – đến hết ngày, thêm ngày nghỉ và bỏ ngày đã đặt, không phải vào Settings.
2. **Given** vừa thêm 01/01–03/01 trong bảng, **When** bấm **Xong**, **Then** Tổng quan ghi "Sắp nghỉ: 01/01 – 03/01" và mục Ngày nghỉ trong Settings có đúng các ngày đó.

## Requirements

- **FR-1101**: Bảng dùng chung nội dung và luật với mục Ngày nghỉ trong Settings (010), gồm cả hộp thoại báo xoá video khi chọn hôm nay.
- **FR-1102**: Giám sát chưa chạy thì vẫn mở bảng xem được, nhưng chưa đổi được ngày nghỉ và bảng ghi rõ lý do.
