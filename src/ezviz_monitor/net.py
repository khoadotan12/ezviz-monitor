"""HTTP client dùng kho chứng chỉ của macOS.

Mạng có proxy kiểm tra TLS (chứng chỉ gốc nằm trong Keychain) làm bộ CA của certifi báo
`CERTIFICATE_VERIFY_FAILED`. `truststore` xác thực bằng Security.framework, giống Safari/curl.
"""

from __future__ import annotations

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


def http_client(**kwargs: Any) -> httpx.Client:
    kwargs.setdefault("verify", ssl_context())
    return httpx.Client(**kwargs)
