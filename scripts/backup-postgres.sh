#!/usr/bin/bash
# Daily backup of the shared PostgreSQL (container "db"): pg_dumpall with every database and role, so a new
# database is covered without editing this script. Kept 14 days on the ZFS pool, where sanoid snapshots, the
# daily archive of backup-rsync.sh and rclone also cover it. Runs as the admin user (docker group).
#
# Restore into an empty cluster (fresh /srv/postgres):
#   gunzip -c pg_dumpall.YYYYMMDD.sql.gz | docker exec -i db psql -U <POSTGRES_USER> -d postgres
#   ("role <POSTGRES_USER> already exists" is expected)

set -euo pipefail

BACKUP_DIR="/mnt/hdd-data/backups/postgres"
RETENTION_DAYS=14
DB_CONTAINER="db"

umask 077
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

db_user=$(docker exec "$DB_CONTAINER" printenv POSTGRES_USER)
out="${BACKUP_DIR}/pg_dumpall.$(date +%Y%m%d).sql.gz"
tmp="${out}.partial"
trap 'rm -f "$tmp"' EXIT

# 1. Full dump (pipefail makes the script fail if pg_dumpall fails)
if ! docker exec "$DB_CONTAINER" pg_dumpall -U "$db_user" | gzip > "$tmp"; then
  echo "ERROR: pg_dumpall failed" >&2
  exit 1
fi

# 2. Check the dump is complete before replacing today's
if ! gunzip -c "$tmp" | tail -n 5 | grep -q 'PostgreSQL database cluster dump complete'; then
  echo "ERROR: incomplete dump: end marker missing" >&2
  exit 1
fi
mv -f "$tmp" "$out"
chmod 600 "$out"  # the default ACL of backups/ ignores umask

# 3. Rotation
find "$BACKUP_DIR" -maxdepth 1 -type f -name 'pg_dumpall.*.sql.gz' -mtime +"$RETENTION_DAYS" -delete
