#!/usr/bin/env bash
# Restore a backup into a NEW database (never over the live one), then verify it.
# NOT EXECUTED in the prototype build environment (no PostgreSQL client tools).
#
# Usage: deployment/backup/restore.sh <file.dump> <target_db>
set -euo pipefail

DUMP="$1"
TARGET="$2"
HOST="${RIDWIP_PG_HOST:-localhost}"
PORT="${RIDWIP_PG_PORT:-5432}"
USER_="${RIDWIP_PG_SUPERUSER:-postgres}"

[ -f "${DUMP}.sha256" ] && sha256sum --check "${DUMP}.sha256"
START=$(date +%s)
createdb --host "$HOST" --port "$PORT" --username "$USER_" "$TARGET"
# Roles are cluster-wide and not in the dump: on a NEW cluster, first apply database/warehouse/000_roles.sql
# (and set the service-account passwords), or restore a `pg_dumpall --roles-only` file.
pg_restore --host "$HOST" --port "$PORT" --username "$USER_" --dbname "$TARGET" \
           --jobs 4 --exit-on-error "$DUMP"
END=$(date +%s)
echo "restored into $TARGET in $((END - START)) s"
python "$(dirname "$0")/verify_restore.py" "${RIDWIP_DW_DB:-ridwip_dw}" "$TARGET"
