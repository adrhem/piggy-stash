#!/usr/bin/bash
# Level 2 backup: syncs the encrypted daily archives and the Immich photo library to Google Drive through an
# rclone "crypt" remote (encrypted before upload). Runs as root right after backup-rsync.sh: see host/cron.
# The rclone config is itself encrypted; its password lives in root's pass store.

RCLONE_LOG="/var/log/rclone_backups.log"
ERRORS=0
REMOTE_NAME="${REMOTE_NAME:-google-drive-crypt}"

rclone_sync() {
  export RCLONE_CONFIG_PASS=$(/bin/pass show rclone_config_pass)

  declare -A BACKUP_DIR_MAP
  BACKUP_DIR_MAP=(
    ['/mnt/hdd-data/backups-archives/']="$REMOTE_NAME:/backups/"
    ['/mnt/hdd-data/photos/immich/library/']="$REMOTE_NAME:/photos/"
  )

  for LOCAL_DIR in "${!BACKUP_DIR_MAP[@]}"; do
    REMOTE_DIR=${BACKUP_DIR_MAP[$LOCAL_DIR]}
    if ! /usr/bin/rclone sync "$LOCAL_DIR" "$REMOTE_DIR" \
      --fast-list \
      --tpslimit 8 \
      --tpslimit-burst 8 \
      --transfers 2 \
      --checkers 4 \
      --log-file="$RCLONE_LOG"; then
      echo "ERROR: rclone sync failed: $LOCAL_DIR -> $REMOTE_DIR" >&2
      ((ERRORS++))
    fi
  done
}

rclone_sync

if [[ $ERRORS -gt 0 ]]; then
  echo "Rclone finished with $ERRORS error(s). See $RCLONE_LOG" >&2
  exit 1
fi
