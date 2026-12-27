"""Đối chiếu backend Python và Swift trên cùng thư mục (specs/100-swift-backend/contracts/parity.md).

Dùng: uv run --system-certs python scripts/compare_backends.py [--connection] [--all]
Chỉ chạy các lệnh đọc. Không in secret; serial chỉ hiện 4 ký tự cuối.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
IGNORED = {"ts", "disk_free_gb"}  # giờ hiện tại và chỗ trống trên ổ đĩa luôn đổi
MISSING = "(không có)"


def flatten(value: Any, path: str = "") -> dict[str, Any]:
    if isinstance(value, dict) and value:
        items = [(f"{path}.{k}" if path else str(k), v) for k, v in value.items()]
    elif isinstance(value, list) and value:
        items = [(f"{path}[{i}]", v) for i, v in enumerate(value)]
    else:
        return {path: value}
    return {k: v for p, item in items for k, v in flatten(item, p).items()}


def same(a: Any, b: Any) -> bool:
    """Bằng nhau cả kiểu: 1 khác true; 5 và 5.0 là một số trong JSON."""
    return a == b and isinstance(a, bool) == isinstance(b, bool)


def shown(path: str, value: Any) -> str:
    name = path.rsplit(".", 1)[-1]
    if value != MISSING and (name == "serial" or name.startswith(("ezviz_app", "telegram_bot", "telegram_chat"))):
        return "****" + str(value)[-4:]
    text = json.dumps(value, ensure_ascii=False)
    return text if len(text) <= 60 else text[:57] + "…"


def compare(first: dict, swift: dict, again: dict) -> list[tuple[str, Any, Any, str]]:
    """`again` là lần chạy Python thứ hai: trường tự đổi trong lúc đo (đang giám sát) thì không kết luận."""
    a, b, c = flatten(first), flatten(swift), flatten(again)
    rows = []
    for path in sorted(a.keys() | b.keys()):
        x, y, z = a.get(path, MISSING), b.get(path, MISSING), c.get(path, MISSING)
        if path in IGNORED:
            result = "ignored"
        elif same(x, y) or same(z, y):
            result = "same"
        else:
            result = "different" if same(x, z) else "ignored"
        rows.append((path, x, y, result))
    return rows


def run(command: list[str]) -> dict:
    done = subprocess.run(command, capture_output=True, text=True, timeout=120)
    try:
        return json.loads(done.stdout)
    except json.JSONDecodeError:
        reason = (done.stderr.strip().splitlines() or ["không có đầu ra"])[-1]
        return {"exit_code": done.returncode, "stderr": reason}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--connection", action="store_true", help="so thêm test-connection (gọi EZVIZ thật, chỉ đọc)")
    parser.add_argument("--all", action="store_true", help="in cả trường giống nhau")
    parser.add_argument("--swift", type=Path, help="đường dẫn ezviz-backend (mặc định: bản build debug)")
    args = parser.parse_args()
    if args.swift is None:
        bin_path = subprocess.run(["swift", "build", "--package-path", str(ROOT / "macos"), "--show-bin-path"],
                                  capture_output=True, text=True, check=True).stdout.strip()
        args.swift = Path(bin_path) / "ezviz-backend"
    if not args.swift.exists():
        print("Chưa build: swift build --package-path macos --product ezviz-backend", file=sys.stderr)
        return 1
    commands = [["status", "--json"], ["settings", "get"]] + ([["test-connection"]] if args.connection else [])
    failed = False
    for command in commands:
        python = [sys.executable, "-m", "ezviz_monitor", *command]
        first, swift, again = run(python), run([str(args.swift), *command]), run(python)
        rows = compare(first, swift, again)
        count = {r: sum(1 for row in rows if row[3] == r) for r in ("same", "different", "ignored")}
        print(f"{' '.join(command)}: {count['same']} giống, {count['different']} khác, {count['ignored']} bỏ qua")
        for path, x, y, result in rows:
            if args.all or result != "same":
                print(f"  {result:9} {path}: python={shown(path, x)} swift={shown(path, y)}")
        failed |= count["different"] > 0 or "exit_code" in first
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
