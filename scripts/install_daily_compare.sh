#!/bin/bash
# Đặt lịch chạy scripts/daily_compare.py mỗi ngày một lần sau 07:30, hoặc khi Mac thức / đăng nhập muộn hơn (100 FR-S18). Gỡ: scripts/install_daily_compare.sh --remove
#   scripts/install_daily_compare.sh <thư mục "python" lấy từ app 1.0.12: Contents/Resources/backend/python>
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL=com.local.ezviz-monitor.compare
ROOT="$HOME/Library/Application Support/ezviz-monitor-compare"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if [ "${1:-}" = --remove ]; then rm -f "$PLIST"; echo "Đã gỡ lịch. Còn thư mục: $ROOT"; exit 0; fi

umask 077
mkdir -p "$ROOT/logs"
[ -n "${1:-}" ] && ditto "$1" "$ROOT/python"
cp "$REPO/scripts/daily_compare.py" "$REPO/scripts/compare_playback.py" "$ROOT/"
"$ROOT/python/bin/python3" -c 'import ezviz_monitor, httpx, tomllib'
rm -f "$PLIST"
add() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST" >/dev/null; }
add Label string "$LABEL"
add ProgramArguments array ""
add ProgramArguments:0 string "$ROOT/python/bin/python3"
add ProgramArguments:1 string "$ROOT/daily_compare.py"
add ProgramArguments:2 string "$REPO"
add StartCalendarInterval dict ""
add StartCalendarInterval:Hour integer 7
add StartCalendarInterval:Minute integer 31
add RunAtLoad bool true
add ProcessType string Background
add EnvironmentVariables dict ""
add EnvironmentVariables:PYTHONDONTWRITEBYTECODE string 1
add EnvironmentVariables:PATH string /opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
add StandardOutPath string "$ROOT/logs/lich.log"
add StandardErrorPath string "$ROOT/logs/lich.log"
plutil -lint "$PLIST" >/dev/null
[ -e "$ROOT/last_day" ] || TZ=Asia/Ho_Chi_Minh date +%F > "$ROOT/last_day"   # lượt đầu là ngày mai
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Đã đặt lịch mỗi ngày sau 07:30: $PLIST"
