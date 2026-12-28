#!/bin/bash
# Dựng app thử dùng backend Swift với dữ liệu riêng (100 FR-S09): chạy cạnh app thật, không đụng dữ liệu, state, log, cài đặt của app thật.
#   macos/scripts/trial_swift_app.sh <HH:MM> <HH:MM>    khung giờ hôm nay để bản thử tự tải video
# Thư mục thử có bản sao .env (chỉ người dùng đọc được); xoá thư mục là xoá hết phần thử.
set -euo pipefail
FROM="$1"; TO="$2"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="${EZVIZ_TRIAL_DIR:-$HOME/Library/Application Support/ezviz-monitor-swift-trial}"
APP="$REPO/build/EZVIZ Monitor Swift.app"
ID=com.local.ezviz-monitor.swift-trial
umask 077
mkdir -p "$ROOT/project" "$ROOT/state" "$ROOT/logs"
cp "$REPO/.env" "$ROOT/project/.env"

python3 - "$REPO/config.toml" "$ROOT/project/config.toml" "$FROM" "$TO" <<'PY'
import re, sys
src, dst, start, end = sys.argv[1:]
s = open(src, encoding="utf-8").read()
s = re.sub(r"(?ms)^\[(notify|playback)\]\n.*?(?=^\[|\Z)", "", s)
for key, value in (("data_dir", "data"), ("open_start", start), ("open_end", end)):
    s, n = re.subn(rf'(?m)^{key} *=.*$', f'{key} = "{value}"', s)
    assert n == 1, key
open(dst, "w", encoding="utf-8").write(s + "\n[notify]\nmacos = false\ntelegram = false\n\n[playback]\nauto = true\n")
PY

swift build --package-path "$REPO/macos" -c release
BIN="$(swift build --package-path "$REPO/macos" -c release --show-bin-path)"
rm -rf "$APP"; umask 022
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/EZVIZMonitor" "$BIN/ezviz-backend" "$APP/Contents/MacOS/"
cp "$REPO/assets/EZVIZ-Monitor.icns" "$APP/Contents/Resources/"
PLIST="$APP/Contents/Info.plist"
add() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST" >/dev/null; }
add CFBundleExecutable string EZVIZMonitor
add CFBundleIconFile string EZVIZ-Monitor
add CFBundleIdentifier string "$ID"
add CFBundleName string "EZVIZ Monitor Swift"
add CFBundlePackageType string APPL
add CFBundleShortVersionString string 1.1.0
add CFBundleVersion string 1.1.0
add LSMinimumSystemVersion string 14.0
add NSHighResolutionCapable bool true
# Mở bằng cách nào cũng dùng đúng thư mục thử.
add LSEnvironment dict ""
add LSEnvironment:EZVIZ_MONITOR_BACKEND string swift
add LSEnvironment:EZVIZ_MONITOR_STATE_DIR string "$ROOT/state"
add LSEnvironment:EZVIZ_MONITOR_LOG_DIR string "$ROOT/logs"
codesign --force --sign - "$APP/Contents/MacOS/ezviz-backend"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
defaults write "$ID" workspacePath "$ROOT/project"
echo "Xong: $APP ($(du -sh "$APP" | cut -f1)), dữ liệu thử: $ROOT"
