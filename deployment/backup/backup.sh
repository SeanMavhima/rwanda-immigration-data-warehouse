#!/usr/bin/env bash
# Logical backup of the RIDWIP warehouse (custom format, compressed) with a SHA-256 checksum.
# Requires the PostgreSQL client tools (pg_dump). NOT EXECUTED in the prototype build
# environment, which had no client tools: see docs/testing/test-strategy.md §3.
#
# Usage: deployment/backup/backup.sh [database] [backup_dir]
# Credentials: use ~/.pgpass or PGPASSWORD from the secrets manager; never put them on the command line.
# Production: prefer pgBackRest (full + differential + WAL archive, encrypted repository).
set -euo pipefail

DB="${1:-${RIDWIP_DW_DB:-ridwip_dw}}"
DIR="${2:-backups}"
HOST="${RIDWIP_PG_HOST:-localhost}"
PORT="${RIDWIP_PG_PORT:-5432}"
USER_="${RIDWIP_PG_SUPERUSER:-postgres}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="${DIR}/${DB}_${STAMP}.dump"

mkdir -p "$DIR"
umask 077                                   # backups contain pseudonymised personal data
pg_dump --host "$HOST" --port "$PORT" --username "$USER_" \
        --format=custom --compress=6 --no-owner --serializable-deferrable \
        --file "$OUT" "$DB"
sha256sum "$OUT" > "${OUT}.sha256"
echo "backup written: $OUT ($(du -h "$OUT" | cut -f1))"
# Encrypt before moving off-host, with a key held outside the database host, e.g.:
#   age -r "$RIDWIP_BACKUP_RECIPIENT" -o "${OUT}.age" "$OUT" && shred -u "$OUT"
