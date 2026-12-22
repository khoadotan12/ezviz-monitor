"""HTTP client dùng kho chứng chỉ của macOS.

Mạng có proxy kiểm tra TLS (chứng chỉ gốc nằm trong Keychain) làm bộ CA của certifi báo
`CERTIFICATE_VERIFY_FAILED`. `truststore` xác thực bằng Security.framework, giống Safari/curl.
"""

from __future__ import annotations

import errno
import socket
import ssl
from typing import Any

import httpx

try:
    import truststore
except ImportError:  # pragma: no cover - thiếu thư viện thì dùng CA mặc định của httpx
    truststore = None


def ssl_context() -> ssl.SSLContext | bool:
    if truststore is None:
        return True
    return truststore.SSLContext(ssl.PROTOCOL_TLS_CLIENT)


UNREACHABLE = {errno.ENETDOWN, errno.ENETUNREACH, errno.EHOSTDOWN, errno.EHOSTUNREACH, errno.EADDRNOTAVAIL}


def is_offline_error(exc: BaseException | None) -> bool:
    """Lỗi do Mac mất mạng (không phân giải được tên miền, không có đường mạng), không phải do máy chủ từ chối."""
    seen: set[int] = set()
    while exc is not None and id(exc) not in seen:
        seen.add(id(exc))
        if isinstance(exc, socket.gaierror) or (isinstance(exc, OSError) and exc.errno in UNREACHABLE):
            return True
        exc = exc.__cause__ or exc.__context__
    return False


def reachable(http: httpx.Client, url: str, timeout: float = 5.0) -> bool:
    """Có tới được máy chủ không. Phản hồi HTTP nào cũng tính là có mạng."""
    try:
        http.head(url, timeout=timeout)
    except httpx.TransportError:
        return False
    return True


def http_client(**kwargs: Any) -> httpx.Client:
    kwargs.setdefault("verify", ssl_context())
    return httpx.Client(**kwargs)
