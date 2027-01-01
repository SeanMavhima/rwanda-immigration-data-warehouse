"""Secure file transfer connector (CSV + SHA-256 manifest).

Simulates an SFTP drop zone. For each ``<name>.csv`` a ``<name>.csv.manifest.json``
must exist with the expected SHA-256 and row count. Files whose checksum or row
count does not match are REJECTED (recorded in ops.file_receipt) and never loaded.
A file already accepted (same SHA-256) is skipped in incremental mode.
"""
from __future__ import annotations

import csv
import hashlib
import io
import json
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Iterator

from .base import SourceRecord


@dataclass
class FileOutcome:
    name: str
    sha256: str
    expected: str | None
    rows: int
    status: str
    reason: str | None = None


@dataclass
class CsvManifestConnector:
    folder: Path
    entity: str = "payment_txn"
    source_system: str = "payment_file"
    primary_key: str = "payment_ref"
    already_accepted: set[str] = field(default_factory=set)
    outcomes: list[FileOutcome] = field(default_factory=list)

    def batches(self) -> Iterator[list[SourceRecord]]:
        if not self.folder.exists():
            return
        for path in sorted(self.folder.glob("*.csv")):
            raw = path.read_bytes()
            sha = hashlib.sha256(raw).hexdigest()
            manifest_path = path.with_name(path.name + ".manifest.json")
            if sha in self.already_accepted:
                self.outcomes.append(FileOutcome(path.name, sha, sha, 0, "duplicate", "already loaded"))
                continue
            if not manifest_path.exists():
                self.outcomes.append(FileOutcome(path.name, sha, None, 0, "rejected", "missing manifest"))
                continue
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            rows = list(csv.DictReader(io.StringIO(raw.decode("utf-8"))))
            if manifest.get("sha256") != sha:
                self.outcomes.append(FileOutcome(path.name, sha, manifest.get("sha256"), len(rows), "rejected", "checksum mismatch"))
                continue
            if int(manifest.get("rows", -1)) != len(rows):
                self.outcomes.append(FileOutcome(path.name, sha, manifest.get("sha256"), len(rows), "rejected", "row count mismatch"))
                continue
            self.outcomes.append(FileOutcome(path.name, sha, sha, len(rows), "accepted"))
            yield [SourceRecord(r[self.primary_key], datetime.fromisoformat(r["paid_at"]), r) for r in rows]
