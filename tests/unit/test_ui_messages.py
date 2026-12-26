"""Câu tiếng Việt backend gửi lên app phải có bản tiếng Anh trong MessageCatalog.swift (006)."""

from __future__ import annotations

import ast
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "src" / "ezviz_monitor"
CATALOG = ROOT / "macos" / "Sources" / "EZVIZMonitorCore" / "MessageCatalog.swift"
MODULES = [
    "app.py", "config.py", "lock.py", "migrations.py", "playback.py", "serve.py", "settings_io.py",
    "ezviz/client.py", "ezviz/errors.py", "store/media.py",
    "monitor/alarms.py", "monitor/auto_playback.py", "monitor/closed_days.py", "monitor/daily.py", "monitor/daily_cleanup.py", "monitor/health.py",
    "monitor/media_retention.py", "monitor/retention.py", "monitor/scheduler.py", "monitor/snapshots.py",
    "notify/dispatcher.py", "notify/macos.py", "notify/telegram.py",
]
VIETNAMESE = re.compile(r"[À-ỹđĐ]")
# Mẫu log có phần thay đổi là chữ: bảng dịch ghi từng câu đầy đủ thay cho mẫu chung.
EXPANDED = {
    "7 · 7: đủ 7/7 đoạn video7": ["7 · 7: đủ 7/7 đoạn video, lưu mới 7 file", "7 · 7: đủ 7/7 đoạn video (đã có sẵn)"],
    "7 đang 7": ["7 đang online", "7 đang offline"],
}
LOG_METHODS = {"debug", "info", "warning", "error", "exception", "critical"}


def catalog() -> tuple[set[str], list[re.Pattern[str]]]:
    exact, rules = set(), []
    for line in CATALOG.read_text(encoding="utf-8").splitlines():
        if " => " not in line or line.startswith("///"):
            continue
        vi = line.split(" => ")[0]
        if "{}" in vi:
            rules.append(re.compile("(.+?)".join(re.escape(p) for p in vi.split("{}")), re.S))
        else:
            exact.add(vi)
    return exact, rules


def sample(node: ast.AST) -> str | None:
    """Câu mẫu: chỗ điền giá trị thay bằng số 7."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return re.sub(r"%(\.\d+)?[sdf]", "7", node.value)
    if isinstance(node, ast.JoinedStr):
        return "".join(v.value if isinstance(v, ast.Constant) else "7" for v in node.values)
    return None


def messages(path: Path) -> list[tuple[int, str]]:
    tree = ast.parse(path.read_text(encoding="utf-8"))
    nodes: list[ast.AST] = []
    for n in ast.walk(tree):
        if isinstance(n, ast.Raise) and isinstance(n.exc, ast.Call):
            nodes += n.exc.args
        elif isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr in LOG_METHODS:
            nodes += n.args[:1]
        elif isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in {"emit", "report"}:
            nodes += n.args
        elif isinstance(n, ast.Dict):
            nodes += [v for k, v in zip(n.keys, n.values, strict=True)
                      if isinstance(k, ast.Constant) and k.value in {"error", "message"}]
        elif isinstance(n, ast.AnnAssign) and getattr(n.target, "id", "") == "_TABLE":
            nodes += [e for t in ast.walk(n) if isinstance(t, ast.Tuple) for e in t.elts]
    found = [(n.lineno, sample(n)) for n in nodes]
    return [(line, text) for line, text in found if text and VIETNAMESE.search(text)]


def test_every_backend_message_has_english_text() -> None:
    exact, rules = catalog()

    def known(text: str) -> bool:
        text = text.strip().removesuffix(".")
        if not VIETNAMESE.search(text) or text in exact or any(r.fullmatch(text) for r in rules):
            return True
        return any(sep in text and all(known(p) for p in text.split(sep)) for sep in (" · ", ". ", " — ", ": "))

    checked, missing = 0, []
    for module in MODULES:
        for line, text in messages(SRC / module):
            checked += 1
            if not all(known(t) for t in EXPANDED.get(text, [text])):
                missing.append(f"{module}:{line}: {text}")
    assert checked > 120
    assert not missing, "Thêm bản tiếng Anh vào MessageCatalog.swift:\n" + "\n".join(missing)
