#!/bin/bash
# Đóng gói "EZVIZ Monitor.app": app SwiftUI + backend Swift (100).
# EZVIZ_BUNDLE_PYTHON=1: đóng gói như 1.0.x, app SwiftUI + Python độc lập + backend ezviz_monitor.
# Dùng: macos/scripts/build_app.sh [thư-mục-đầu-ra]   (mặc định: <repo>/build)
# Cần: Xcode/Swift 5.10+; bản kèm Python cần thêm uv.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(cd "$HERE/.." && pwd)"
REPO="$(cd "$MACOS_DIR/.." && pwd)"
OUT_DIR="${1:-$REPO/build}"
APP="$OUT_DIR/EZVIZ Monitor.app"
CONTENTS="$APP/Contents"
PY_VERSION="${EZVIZ_PYTHON_VERSION:-3.11}"
UV_FLAGS=(--system-certs)

say() { printf '==> %s\n' "$*"; }

WITH_PYTHON="${EZVIZ_BUNDLE_PYTHON:-0}"
[ "$WITH_PYTHON" != 1 ] || command -v uv >/dev/null || { echo "Thiếu uv (https://docs.astral.sh/uv/)" >&2; exit 1; }
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$REPO/pyproject.toml" | head -1)"

say "Build Swift (release)"
swift build --package-path "$MACOS_DIR" -c release
BIN_DIR="$(swift build --package-path "$MACOS_DIR" -c release --show-bin-path)"

say "Dựng bundle ở $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN_DIR/EZVIZMonitor" "$CONTENTS/MacOS/EZVIZMonitor"
cp "$BIN_DIR/ezviz-backend" "$CONTENTS/MacOS/ezviz-backend"
cp "$REPO/assets/EZVIZ-Monitor.icns" "$CONTENTS/Resources/EZVIZ-Monitor.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>vi</string>
    <key>CFBundleLocalizations</key><array><string>vi</string><string>en</string></array>
    <key>CFBundleExecutable</key><string>EZVIZMonitor</string>
    <key>CFBundleIconFile</key><string>EZVIZ-Monitor</string>
    <key>CFBundleIdentifier</key><string>com.local.ezviz-monitor.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>EZVIZ Monitor</string>
    <key>CFBundleDisplayName</key><string>EZVIZ Monitor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSSupportsSuddenTermination</key><false/>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>EZVIZ Monitor đọc config.toml/.env và lưu ảnh camera vào thư mục dự án bạn chọn. (Reads config.toml/.env and saves camera images in the project folder you choose.)</string>
</dict>
</plist>
PLIST

if [ "$WITH_PYTHON" = 1 ]; then
say "Chép Python $PY_VERSION độc lập"
uv python install "${UV_FLAGS[@]}" "$PY_VERSION" >/dev/null
UV_PY="$(uv python find "$PY_VERSION")"
PY_HOME="$("$UV_PY" -c 'import sys; print(sys.base_prefix)')"
PY_DEST="$CONTENTS/Resources/backend/python"
mkdir -p "$CONTENTS/Resources/backend"
ditto "$PY_HOME" "$PY_DEST"
PY="$PY_DEST/bin/python3"
"$PY" -c 'import sys; assert sys.version_info >= (3, 11)'

say "Cài backend ezviz_monitor và thư viện vào Python của app"
uv pip install "${UV_FLAGS[@]}" --python "$PY" --break-system-packages --no-cache --reinstall-package ezviz-monitor "$REPO"

say "Dọn bớt và biên dịch sẵn .pyc (app không ghi vào bundle khi chạy)"
STDLIB="$PY_DEST/lib/python$PY_VERSION"
rm -rf "$STDLIB/test" "$STDLIB/idlelib" "$STDLIB/turtledemo" "$STDLIB/tkinter" \
       "$STDLIB/lib-dynload/_tkinter"*.so "$PY_DEST/lib/tcl"* "$PY_DEST/lib/tk"* "$PY_DEST/lib/itcl"* \
       "$PY_DEST/share" "$PY_DEST/include"
find "$PY_DEST" -name '__pycache__' -type d -prune -exec rm -rf {} +
"$PY" -m compileall -q -j 0 "$STDLIB" >/dev/null || true

say "Kiểm tra backend trong bundle"
"$PY" -I -c 'import ezviz_monitor, httpx, dotenv, tomli_w; print("backend", ezviz_monitor.__file__)'

find "$PY_DEST" -type f \( -name '*.so' -o -name '*.dylib' \) -exec codesign --force --sign - {} + 2>/dev/null
codesign --force --sign - "$PY_DEST/bin/python$PY_VERSION"
fi

say "Ký ad-hoc"
codesign --force --sign - --identifier com.local.ezviz-monitor.backend "$CONTENTS/MacOS/ezviz-backend"
codesign --force --sign - --identifier com.local.ezviz-monitor.app "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Xong: $APP ($(du -sh "$APP" | cut -f1))"
