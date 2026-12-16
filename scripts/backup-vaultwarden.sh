#!/usr/bin/bash

# Vaultwarden backup and restore (PostgreSQL + data volume). Runs as the admin user: see host/cron.
# Writes a password-protected zip with the compressed database dump plus attachments, sends, RSA keys and config.
# Retention: 7 days. Zip password in: pass backups/vaultwarden
# zip -P uses legacy ZipCrypto; the copy is also inside the GPG-encrypted daily archive (backup-rsync.sh).

set -euo pipefail

BACKUP_DIR="/mnt/hdd-data/backups/vaultwarden"
RETENTION_DAYS=7
PASS_KEY="backups/vaultwarden"
DB_CONTAINER="db"
VW_CONTAINER="vaultwarden"
DB_USER="vaultwarden"
DB_NAME="vaultwarden"

# ─── Functions ────────────────────────────────────────────────────────────────

cleanup() {
  [[ -n "${TMP_DIR:-}" ]] && rm -rf "$TMP_DIR"
}

get_password() {
  local pw
  if ! pw=$(pass "$PASS_KEY" 2>/dev/null); then
    echo "ERROR: could not read the password from pass ($PASS_KEY)" >&2
    echo "       Create it with: pass insert $PASS_KEY" >&2
    exit 1
  fi
  echo "$pw"
}

do_backup() {
  local date_str
  date_str=$(date +%Y%m%d)
  local backup_file="backup.${date_str}.zip"
  TMP_DIR=$(mktemp -d)
  trap cleanup EXIT

  local zip_password
  zip_password=$(get_password)

  # 1. PostgreSQL database dump (gzip)
  if ! docker exec "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" \
    | gzip > "${TMP_DIR}/vaultwarden.sql.gz"; then
    echo "ERROR: pg_dump failed" >&2
    exit 1
  fi

  # 2. Copy the volume contents (without sqlite, logs, cache, tmp)
  mkdir -p "${TMP_DIR}/data"
  if ! docker exec "$VW_CONTAINER" tar -c -C /data \
    --exclude='db.sqlite3*' \
    --exclude='vaultwarden.log' \
    --exclude='icon_cache' \
    --exclude='tmp' \
    . | tar -x -C "${TMP_DIR}/data/"; then
    echo "ERROR: data export failed" >&2
    exit 1
  fi

  # 3. Create the encrypted zip
  if ! (cd "$TMP_DIR" && zip -q -r -P "$zip_password" "${BACKUP_DIR}/${backup_file}" .); then
    echo "ERROR: zip creation failed" >&2
    exit 1
  fi

  # 4. Rotation: keep only the latest $RETENTION_DAYS backups
  ls -1t "${BACKUP_DIR}"/backup.*.zip 2>/dev/null \
    | tail -n +$((RETENTION_DAYS + 1)) \
    | xargs -r rm -f
}

do_restore() {
  local backup_file="${1:-}"

  if [[ -z "$backup_file" ]]; then
    echo "Usage: $0 restore <file.zip>"
    echo ""
    echo "Available backups:"
    ls -1t "${BACKUP_DIR}"/backup.*.zip 2>/dev/null || echo "  (none)"
    exit 1
  fi

  if [[ ! -f "$backup_file" ]]; then
    # Try a path relative to the backup folder
    if [[ -f "${BACKUP_DIR}/${backup_file}" ]]; then
      backup_file="${BACKUP_DIR}/${backup_file}"
    else
      echo "ERROR: file not found: $backup_file" >&2
      exit 1
    fi
  fi

  local zip_password
  zip_password=$(get_password)

  TMP_DIR=$(mktemp -d)
  trap cleanup EXIT

  echo "Extracting backup: $backup_file"
  if ! unzip -P "$zip_password" "$backup_file" -d "$TMP_DIR"; then
    echo "ERROR: unzip failed (wrong password?)" >&2
    exit 1
  fi

  # Check the dump is there
  if [[ ! -f "${TMP_DIR}/vaultwarden.sql.gz" ]]; then
    echo "ERROR: vaultwarden.sql.gz not found in backup" >&2
    exit 1
  fi

  echo ""
  echo "WARNING: this replaces ALL Vaultwarden data."
  echo "   - PostgreSQL database ($DB_NAME)"
  echo "   - Data files (attachments, sends, RSA keys, config)"
  echo ""
  read -r -p "Continue? (y/N): " confirm
  if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
    echo "Restore cancelled."
    exit 0
  fi

  # 1. Restore the database
  echo "Restoring PostgreSQL database..."
  if ! gunzip -c "${TMP_DIR}/vaultwarden.sql.gz" \
    | docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" \
      --set ON_ERROR_STOP=on -q; then
    echo "ERROR: Database restore failed" >&2
    exit 1
  fi

  # 2. Restore the data files
  if [[ -d "${TMP_DIR}/data" ]]; then
    echo "Restoring data volume..."
    if ! docker cp "${TMP_DIR}/data/." "${VW_CONTAINER}:/data/"; then
      echo "ERROR: Data restore failed" >&2
      exit 1
    fi
  fi

  # 3. Restart Vaultwarden so it picks up the changes
  echo "Restarting Vaultwarden..."
  docker restart "$VW_CONTAINER"

  echo "Restore completed successfully."
}

# ─── Main ─────────────────────────────────────────────────────────────────────

case "${1:-backup}" in
  backup)
    do_backup
    ;;
  restore)
    do_restore "${2:-}"
    ;;
  *)
    echo "Usage: $0 {backup|restore <file.zip>}"
    exit 1
    ;;
esac
