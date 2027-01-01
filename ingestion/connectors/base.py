"""Connector contract shared by every ingestion path.

A connector yields batches of :class:`SourceRecord`. The Bronze loader is the only
component that writes to the warehouse, so every connector (relational, file, event)
inherits the same idempotency, hashing and lineage behaviour.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Iterator, Protocol
from uuid import UUID

KIGALI = timezone(timedelta(hours=2))


@dataclass(frozen=True)
class SourceRecord:
    source_pk: str
    source_updated_at: datetime | None
    payload: dict[str, Any]


class Connector(Protocol):
    entity: str
    source_system: str

    def batches(self) -> Iterator[list[SourceRecord]]:
        ...


def _default(o: Any) -> Any:
    if isinstance(o, (datetime, date)):
        return o.isoformat()
    if isinstance(o, (Decimal, UUID)):
        return str(o)
    raise TypeError(f"not JSON serialisable: {type(o)}")


def canonical_json(payload: dict[str, Any]) -> str:
    return json.dumps(payload, default=_default, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def record_hash(payload_json: str) -> str:
    """Content hash for idempotency (not a security control; md5 is sufficient here)."""
    return hashlib.md5(payload_json.encode("utf-8")).hexdigest()


def as_aware(ts: datetime | None) -> datetime | None:
    """Source systems that store local time without a zone are interpreted as Africa/Kigali."""
    if ts is None:
        return None
    return ts if ts.tzinfo else ts.replace(tzinfo=KIGALI)
