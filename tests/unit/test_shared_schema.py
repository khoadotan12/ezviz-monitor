"""Bản Swift dùng chung state DB và README với bản Python (100 FR-S01, FR-S15): hai bên phải giống từng dòng."""

from __future__ import annotations

import re
import textwrap
from pathlib import Path

from ezviz_monitor.monitor.daily import TEMPLATE
from ezviz_monitor.store.state import SCHEMA

BACKEND = Path(__file__).resolve().parents[2] / "macos" / "Sources" / "EZVIZBackend"


def block(name: str, start: str, end: str) -> str:
    source = (BACKEND / name).read_text(encoding="utf-8")
    return textwrap.dedent(source.split(start, 1)[1].split(end, 1)[0])


def test_state_schema_is_identical() -> None:
    swift = block("Store/StateStore.swift", 'static let schema = """\n', '"""')
    assert [line.strip() for line in swift.split("\n") if line.strip()] == [line.strip() for line in SCHEMA.split("\n") if line.strip()]


def test_chatgpt_readme_is_identical() -> None:
    swift = block("Store/ChatGPTReadme.swift", 'static let template = #"""\n', '"""#')
    assert swift.strip() == TEMPLATE.strip()
    names = set(re.findall(r'^\s+"(\w+)": ', (BACKEND / "Store/ChatGPTReadme.swift").read_text(encoding="utf-8"), re.M))
    assert set(re.findall(r"\{(\w+)\}", TEMPLATE)) <= names
