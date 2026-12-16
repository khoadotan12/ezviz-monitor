"""Lưu file media theo data-model.md §5: tên theo giờ địa phương, ghi `.part` rồi `os.replace`."""

from __future__ import annotations

import logging
import os
import threading
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

import httpx

from ezviz_monitor.clock import file_stamp
from ezviz_monitor.logging_setup import redact_url
from ezviz_monitor.net import http_client

log = logging.getLogger(__name__)


class DownloadError(Exception):
    pass


def _blocked_by_proxy(response: httpx.Response) -> bool:
    """403 do proxy công ty (Squid…) trả về, không phải do máy chủ EZVIZ."""
    if response.status_code not in (403, 407):
        return False
    server = response.headers.get("server", "").lower()
    return "x-squid-error" in response.headers or server.startswith("squid") or response.status_code == 407


class MediaStore:
    def __init__(self, data_dir: Path, http: httpx.Client | None = None) -> None:
        self.data_dir = data_dir
        self.http = http or http_client(timeout=60, follow_redirects=True)
        self._lock = threading.Lock()
        self._reserved: set[Path] = set()

    def reserve(self, kind: str, camera: str, when: datetime, ext: str) -> Path:
        """Chọn tên file chưa dùng: `<kind>/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].<ext>` (N từ 2)."""
        folder = self.data_dir / kind / camera
        folder.mkdir(parents=True, exist_ok=True)
        stem = file_stamp(when)
        with self._lock:
            n = 1
            while True:
                name = f"{stem}.{ext}" if n == 1 else f"{stem}_{n}.{ext}"
                path = folder / name
                part = path.with_name(path.name + ".part")
                if not path.exists() and not part.exists() and path not in self._reserved:
                    self._reserved.add(path)
                    return path
                n += 1

    def release(self, path: Path) -> None:
        with self._lock:
            self._reserved.discard(path)

    def relative(self, path: Path) -> str:
        return path.relative_to(self.data_dir).as_posix()

    def write_bytes(self, path: Path, data: bytes) -> str:
        part = path.with_name(path.name + ".part")
        try:
            with open(part, "wb") as fh:
                fh.write(data)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(part, path)
        finally:
            part.unlink(missing_ok=True)
            self.release(path)
        return self.relative(path)

    def download(self, url: str, kind: str, camera: str, when: datetime, ext: str = "jpg") -> str:
        """Tải URL về file media; trả đường dẫn tương đối với `data/` (dùng '/')."""
        path = self.reserve(kind, camera, when, ext)
        part = path.with_name(path.name + ".part")
        try:
            with self.http.stream("GET", url) as response:
                if response.status_code != 200:
                    if _blocked_by_proxy(response):
                        raise DownloadError(
                            f"proxy của mạng đang dùng chặn máy chủ ảnh EZVIZ {urlsplit(url).netloc} "
                            "(HTTP 403 từ proxy). Đổi sang mạng khác (wifi nhà, 4G) hoặc nhờ quản trị mạng mở cổng này"
                        )
                    raise DownloadError(f"HTTP {response.status_code} khi tải {redact_url(url)}")
                with open(part, "wb") as fh:
                    for chunk in response.iter_bytes():
                        fh.write(chunk)
                    fh.flush()
                    os.fsync(fh.fileno())
            if part.stat().st_size == 0:
                raise DownloadError(f"File rỗng khi tải {redact_url(url)}")
            os.replace(part, path)
        except httpx.HTTPError as exc:
            log.warning("Tải %s lỗi: %s", redact_url(url), type(exc).__name__)
            raise DownloadError(f"Lỗi mạng khi tải {redact_url(url)}") from None
        finally:
            part.unlink(missing_ok=True)
            self.release(path)
        return self.relative(path)
