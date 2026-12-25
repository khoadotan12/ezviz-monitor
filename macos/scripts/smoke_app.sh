#!/bin/bash
# Smoke test cho bản .app đã đóng gói, với dữ liệu tách biệt (005 §6).
# Không đụng workspace, state, log hay UserDefaults thật: dùng thư mục tạm.
#   macos/scripts/smoke_app.sh [đường dẫn .app]
#   EZVIZ_SMOKE_EMPTY=1: không tạo ảnh và video mẫu, để xem các màn hình lúc trống.
set -euo pipefail
APP="${1:-$(cd "$(dirname "$0")/../.." && pwd)/build/EZVIZ Monitor.app}"
BIN="$APP/Contents/MacOS/EZVIZMonitor"
[ -x "$BIN" ] || { echo "Không thấy $BIN — chạy macos/scripts/build_app.sh trước" >&2; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ezviz-smoke.XXXXXX")"
WS="$ROOT/workspace dữ liệu"   # có dấu cách và chữ có dấu
OUT="$ROOT/out"
mkdir -p "$WS/data/snapshots/C6N" "$ROOT/state" "$ROOT/logs" "$OUT"
TODAY="$(TZ=Asia/Ho_Chi_Minh date +%F)"
cat > "$WS/config.toml" <<TOML
data_dir = "data"
[schedule]
open_start = "06:00"
open_end = "13:30"
[[cameras]]
name = "C6N"
serial = "SMOKEC6N"
door = true
[[cameras]]
name = "H3C"
serial = "SMOKEH3C"
TOML
printf '{"id":"smoke-1","type":"scheduled","date":"%s"}\n' "$TODAY" > "$WS/data/events.jsonl"

if [ "${EZVIZ_SMOKE_EMPTY:-0}" != 1 ]; then
  mkdir -p "$WS/data/playback/C6N/$TODAY"
  touch "$WS/data/snapshots/C6N/${TODAY}_06-00-00.jpg" "$WS/data/playback/C6N/$TODAY/C6N_${TODAY//-/}_060000-060500.mp4"
fi

echo "Thư mục smoke: $ROOT"
env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy -u ALL_PROXY -u all_proxy \
  EZVIZ_SMOKE_DIR="$OUT" EZVIZ_SMOKE_WORKSPACE="$WS" EZVIZ_SMOKE_QUIT=1 EZVIZ_SMOKE_LANGUAGE="${EZVIZ_SMOKE_LANGUAGE:-vi}" \
  EZVIZ_MONITOR_STATE_DIR="$ROOT/state" EZVIZ_MONITOR_LOG_DIR="$ROOT/logs" \
  "$BIN" >"$ROOT/app.log" 2>&1 &
PID=$!
for _ in $(seq 1 240); do kill -0 "$PID" 2>/dev/null || break; sleep 0.5; done
if kill -0 "$PID" 2>/dev/null; then echo "✘ App chưa tự thoát sau 120 giây" >&2; kill "$PID"; exit 1; fi
wait "$PID" || true
sleep 1
LEFT="$(pgrep -f "$ROOT" || true)"
cat "$OUT/report.json"
if [ -n "$LEFT" ]; then echo "✘ Còn tiến trình sót: $LEFT" >&2; exit 1; fi
echo "✔ Không còn tiến trình nào của lần chạy smoke. Ảnh: $OUT"
