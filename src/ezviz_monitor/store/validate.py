"""`validate-data` (SC-004): kiểm tra `events.jsonl` theo schema trong package và đối chiếu file media.

Chỉ dùng thư viện chuẩn: trường bắt buộc, enum, kiểu và pattern đọc từ file schema.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from importlib import resources
from pathlib import Path
from typing import Any

MEDIA_SUFFIXES = {".jpg", ".mp4"}
_TYPES = {
    "string": str,
    "boolean": bool,
    "integer": int,
    "number": (int, float),
    "array": list,
    "object": dict,
    "null": type(None),
}


@dataclass
class ValidationReport:
    errors: list[str] = field(default_factory=list)
    records: int = 0
    lines: int = 0
    files: int = 0
    expired: int = 0  # ảnh đã bị dọn (ngày N-4 trở về trước); dòng trong events.jsonl vẫn giữ (30 ngày)

    @property
    def ok(self) -> bool:
        return not self.errors


def load_schema() -> dict[str, Any]:
    text = resources.files("ezviz_monitor.store").joinpath("events-jsonl.schema.json").read_text(encoding="utf-8")
    return json.loads(text)


def _type_ok(value: Any, expected: str | list[str]) -> bool:
    names = expected if isinstance(expected, list) else [expected]
    for name in names:
        py = _TYPES[name]
        if name in ("integer", "number") and isinstance(value, bool):
            continue
        if isinstance(value, py):
            return True
    return False


def _check_property(name: str, value: Any, spec: dict[str, Any]) -> str | None:
    if "enum" in spec and value not in spec["enum"]:
        return f"{name} = {value!r} không thuộc {spec['enum']}"
    if "const" in spec and value != spec["const"]:
        return f"{name} phải là {spec['const']!r}"
    if "type" in spec and not _type_ok(value, spec["type"]):
        return f"{name} sai kiểu (cần {spec['type']})"
    if isinstance(value, str) and "pattern" in spec and not re.search(spec["pattern"], value):
        return f"{name} = {value!r} sai định dạng"
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in spec and value < spec["minimum"]:
            return f"{name} phải ≥ {spec['minimum']}"
        if "maximum" in spec and value > spec["maximum"]:
            return f"{name} phải ≤ {spec['maximum']}"
        if "exclusiveMinimum" in spec and value <= spec["exclusiveMinimum"]:
            return f"{name} phải > {spec['exclusiveMinimum']}"
    if isinstance(value, list) and isinstance(spec.get("items"), dict):
        item_spec = spec["items"]
        for i, item in enumerate(value):
            if item_spec.get("type") == "object" and isinstance(item, dict):
                for req in item_spec.get("required", []):
                    if req not in item:
                        return f"{name}[{i}] thiếu {req}"
                for key, sub in item_spec.get("properties", {}).items():
                    if key in item:
                        err = _check_property(f"{name}[{i}].{key}", item[key], sub)
                        if err:
                            return err
            else:
                err = _check_property(f"{name}[{i}]", item, item_spec)
                if err:
                    return err
    return None


def check_record(record: Any, schema: dict[str, Any]) -> list[str]:
    if not isinstance(record, dict):
        return ["dòng không phải JSON object"]
    errors = [f"thiếu trường {k}" for k in schema.get("required", []) if k not in record]
    props = schema.get("properties", {})
    for key, value in record.items():
        if key in props:
            err = _check_property(key, value, props[key])
            if err:
                errors.append(err)
    for rule in schema.get("allOf", []):
        cond = rule.get("if", {})
        required_for_cond = cond.get("required", [])
        if any(k not in record for k in required_for_cond):
            continue
        if all(
            record.get(k) == spec.get("const") for k, spec in cond.get("properties", {}).items() if "const" in spec
        ):
            then = rule.get("then", {})
            errors += [f"thiếu trường {k} (bắt buộc với {record.get('type')})" for k in then.get("required", [])
                       if k not in record]
            for key, spec in then.get("properties", {}).items():
                if key in record:
                    err = _check_property(key, record[key], spec)
                    if err:
                        errors.append(err)
    return errors


def _expired(rel: str, cleaned_through: Any) -> bool:
    """Ảnh trong snapshots/ thuộc ngày đã tới lượt dọn: thiếu file là bình thường, không phải lỗi."""
    if cleaned_through is None or not rel.startswith("snapshots/"):
        return False
    from ezviz_monitor.monitor.media_retention import media_day

    day = media_day("snapshots", Path(rel).name)
    return day is not None and day <= cleaned_through


def validate(data_dir: Path, cleaned_through: Any = None) -> ValidationReport:
    report = ValidationReport()
    schema = load_schema()
    path = data_dir / "events.jsonl"
    latest: dict[str, tuple[int, dict[str, Any]]] = {}
    if path.exists():
        with open(path, encoding="utf-8") as fh:
            for lineno, line in enumerate(fh, start=1):
                if not line.strip():
                    continue
                report.lines += 1
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    report.errors.append(f"dòng {lineno}: không phải JSON hợp lệ")
                    continue
                for err in check_record(record, schema):
                    report.errors.append(f"dòng {lineno}: {err}")
                if isinstance(record, dict) and isinstance(record.get("id"), str):
                    latest[record["id"]] = (lineno, record)
    report.records = len(latest)

    # Theo dòng cuối của mỗi id: file "ok" phải tồn tại; mỗi file chỉ một id trỏ tới.
    owners: dict[str, list[str]] = {}
    for rid, (lineno, record) in latest.items():
        for field_name, status_name in (("image", "image_status"), ("clip", "clip_status")):
            rel = record.get(field_name)
            if record.get(status_name) == "ok" and rel and not (data_dir / rel).is_file():
                if _expired(rel, cleaned_through):
                    report.expired += 1
                    continue
                report.errors.append(f"dòng {lineno}: {status_name} = ok nhưng không có file {rel}")
            if rel:
                owners.setdefault(rel, []).append(rid)
    for rel, ids in owners.items():
        if len(ids) > 1:
            report.errors.append(f"file {rel} có {len(ids)} id khác nhau trỏ tới: {', '.join(sorted(ids))}")
    for media in sorted(p for p in data_dir.rglob("*") if p.is_file() and p.suffix.lower() in MEDIA_SUFFIXES):
        # Manual SD exports are independent of alarms, including their temporary MP4 files.
        if media.relative_to(data_dir).parts[0] == "playback" and media.suffix.lower() == ".mp4":
            continue
        report.files += 1
        rel = media.relative_to(data_dir).as_posix()
        if rel not in owners:
            report.errors.append(f"file {rel} không có dòng nào trong events.jsonl trỏ tới")
    return report
