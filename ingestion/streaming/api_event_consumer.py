"""Idempotent consumer for NPIU flight-level API aggregate events.

The prototype reads JSON-lines "topic segments" from the landing zone. A production
deployment swaps :class:`JsonLinesTopic` for a broker client (for example Kafka or
RabbitMQ with mTLS) that provides the same ``messages()`` iterator. Delivery is
treated as at-least-once: duplicates are dropped by ``message_id``, both inside a
batch and across runs (ops.processed_message).

PURPOSE LIMITATION: the consumer accepts ONLY flight-level aggregate fields. A
message carrying any passenger-level field is rejected, which guards against
upstream scope creep into PNR data (Law 006/2024).
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Iterator

from ingestion.connectors.base import SourceRecord

ALLOWED_FIELDS = {"message_id", "flight_no", "carrier_code", "other_airport", "scheduled_at", "direction",
                  "transmission", "passengers_total", "crew_total"}


class JsonLinesTopic:
    def __init__(self, folder: Path):
        self.folder = folder

    def messages(self) -> Iterator[dict]:
        if not self.folder.exists():
            return
        for path in sorted(self.folder.glob("*.jsonl")):
            with path.open(encoding="utf-8") as fh:
                for line in fh:
                    line = line.strip()
                    if line:
                        yield json.loads(line)


@dataclass
class ApiEventConsumer:
    topic: JsonLinesTopic
    processed: set[str]
    entity: str = "api_flight_msg"
    source_system: str = "api_events"
    batch_size: int = 20_000
    rejected: list[tuple[str, str]] = field(default_factory=list)
    duplicates: int = 0
    accepted_ids: list[str] = field(default_factory=list)

    def batches(self) -> Iterator[list[SourceRecord]]:
        batch: list[SourceRecord] = []
        seen = set(self.processed)
        for msg in self.topic.messages():
            mid = str(msg.get("message_id", ""))
            extra = set(msg) - ALLOWED_FIELDS
            if not mid:
                self.rejected.append(("<none>", "missing message_id"))
                continue
            if extra:
                self.rejected.append((mid, f"non-aggregate fields refused: {sorted(extra)}"))
                continue
            if mid in seen:
                self.duplicates += 1
                continue
            seen.add(mid)
            self.accepted_ids.append(mid)
            batch.append(SourceRecord(mid, datetime.fromisoformat(msg["scheduled_at"]), msg))
            if len(batch) >= self.batch_size:
                yield batch
                batch = []
        if batch:
            yield batch
