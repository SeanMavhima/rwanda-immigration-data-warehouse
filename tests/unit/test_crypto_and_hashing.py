"""Unit tests (no database): password hashing, TOTP against RFC 6238 vectors, and the
canonical JSON / record hash used for idempotent Bronze loads."""
from __future__ import annotations

import base64
from datetime import date, datetime, timezone

import pytest

from app.security.crypto import hash_password, totp, verify_password, verify_totp
from ingestion.connectors.base import canonical_json, record_hash

# RFC 6238 Appendix B, SHA-1 key "12345678901234567890", 8 digits.
RFC_SECRET = base64.b32encode(b"12345678901234567890").decode().rstrip("=")
RFC_VECTORS = [(59, "94287082"), (1111111109, "07081804"), (1111111111, "14050471"),
               (1234567890, "89005924"), (2000000000, "69279037"), (20000000000, "65353130")]


@pytest.mark.parametrize("at,expected", RFC_VECTORS)
def test_totp_matches_rfc6238_vectors(at, expected):
    assert totp(RFC_SECRET, at=at, digits=8) == expected


def test_verify_totp_window_and_rejections():
    code = totp(RFC_SECRET, at=1_000_000)
    assert verify_totp(RFC_SECRET, code, at=1_000_000)
    assert verify_totp(RFC_SECRET, code, at=1_000_000 + 30)        # one step of clock drift
    assert not verify_totp(RFC_SECRET, code, at=1_000_000 + 90)    # outside the window
    assert not verify_totp(RFC_SECRET, "", at=1_000_000)
    assert not verify_totp(RFC_SECRET, "12a456", at=1_000_000)


def test_password_hash_roundtrip_and_salting():
    h1, h2 = hash_password("Correct horse", iterations=1_000), hash_password("Correct horse", iterations=1_000)
    assert h1 != h2                                   # random salt
    assert h1.startswith("pbkdf2_sha256$1000$")
    assert verify_password("Correct horse", h1)
    assert not verify_password("correct horse", h1)
    assert not verify_password("x", "md5$abc")        # unknown algorithm
    assert not verify_password("x", "garbage")        # malformed


def test_canonical_json_is_order_independent_and_typed():
    a = {"b": 1, "a": date(2026, 1, 2), "t": datetime(2026, 1, 2, 3, 4, tzinfo=timezone.utc), "n": "Kigali é"}
    b = dict(reversed(list(a.items())))
    assert canonical_json(a) == canonical_json(b)
    assert record_hash(canonical_json(a)) == record_hash(canonical_json(b))
    assert "é" in canonical_json(a)                    # no ASCII escaping, so the hash is stable across encoders
    assert record_hash(canonical_json({**a, "b": 2})) != record_hash(canonical_json(a))
