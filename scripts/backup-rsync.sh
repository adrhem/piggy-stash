#!/usr/bin/bash
# Level 1 backup: mirrors service configs, secrets and data to the ZFS pool, then writes a daily
# GPG-encrypted archive of the mirror (7 days). Runs as root (reads /etc and /root): see host/cron.
# Decrypt: gpg -d backup-YYYY-MM-DD.tar.gz.gpg | tar -xzf -

RSYNC="/bin/rsync --archive --times --partial --mkpath --delete"
BACKUP_BASE="/mnt/hdd-data/backups"
ARCHIVE_DIR="/mnt/hdd-data/backups-archives"
DOCKER_DIR="${DOCKER_DIR:-$(realpath "$(dirname "$0")/../services")}"
ADMIN_USER="${ADMIN_USER:-admin}"  # owns the backups (with group docker) and has its own crontab
ERRORS=0

sync_entries() {
  for entry in "$@"; do
    local src="${entry%%|*}"
    local dst="${entry##*|}"
    if ! $RSYNC "$src" "$dst"; then
      echo "ERROR: $src -> $dst" >&2
      ((ERRORS++))
    fi
  done
}

create_archive() {
  local today archive_file pw st
  today=$(date +%Y-%m-%d)
  archive_file="$ARCHIVE_DIR/backup-$today.tar.gz.gpg"

  mkdir -p "$ARCHIVE_DIR"

  # Symmetric AES-256 key in root's pass store.
  pw=$(/bin/pass show tar_archive_pass 2>/dev/null | head -n1)
  if [[ -z "$pw" ]]; then
    echo "ERROR: pass tar_archive_pass is empty or unreadable; $archive_file not created" >&2
    ((ERRORS++))
    return 1
  fi

  # The key goes through a file descriptor (printf is a builtin): never in argv or on disk.
  tar -I 'gzip -1' -cf - -C "$BACKUP_BASE" . \
    | gpg --batch --yes --quiet --symmetric --cipher-algo AES256 --compress-algo none \
          --pinentry-mode loopback --passphrase-file <(printf '%s' "$pw") -o "$archive_file.tmp"
  st=("${PIPESTATUS[@]}")
  unset pw
  if [[ ${st[0]} -ne 0 || ${st[1]} -ne 0 ]]; then
    echo "ERROR: Failed to create snapshot $archive_file (tar=${st[0]} gpg=${st[1]})" >&2
    rm -f "$archive_file.tmp"
    ((ERRORS++))
    return 1
  fi
  # Explicit 640: the folder's default ACL would otherwise decide.
  chmod 640 "$archive_file.tmp" && mv -f "$archive_file.tmp" "$archive_file"

  # 7-day rotation
  find "$ARCHIVE_DIR" -maxdepth 1 -type f -name "backup-*.tar.gz*" -mtime +7 -delete

  chown -R "$ADMIN_USER:docker" "$ARCHIVE_DIR"
}

# source|destination. --delete mirrors: whatever no longer exists at the source is removed from the copy.
ENTRIES=(
  # immich (thumbs and encoded-video are regenerated)
  "$DOCKER_DIR/immich/compose.yaml|$BACKUP_BASE/docker/immich/"
  "$DOCKER_DIR/immich/.env|$BACKUP_BASE/docker/immich/"
  "/mnt/hdd-data/photos/immich/backups/|$BACKUP_BASE/immich/backups/"
  "/mnt/hdd-data/photos/immich/profile/|$BACKUP_BASE/immich/profile/"
  "/mnt/hdd-data/photos/immich/upload/|$BACKUP_BASE/immich/upload/"
  # home-assistant (its own automatic backups)
  "$DOCKER_DIR/home-assistant/compose.yaml|$BACKUP_BASE/docker/home-assistant/"
  "$DOCKER_DIR/home-assistant/config/backups/|$BACKUP_BASE/home-assistant/"
  # jellyfin. network.xml holds KnownProxies 172.16.0.0/12: without it Jellyfin logs the Docker network IP
  # and CrowdSec never sees the attacker.
  "$DOCKER_DIR/jellyfin/compose.yaml|$BACKUP_BASE/docker/jellyfin/"
  "$DOCKER_DIR/jellyfin/.env|$BACKUP_BASE/docker/jellyfin/"
  "$DOCKER_DIR/jellyfin/config/config/network.xml|$BACKUP_BASE/docker/jellyfin/"
  # vaultwarden (database: backup-postgres.sh and backup-vaultwarden.sh)
  "$DOCKER_DIR/vaultwarden/compose.yaml|$BACKUP_BASE/docker/vaultwarden/"
  "$DOCKER_DIR/vaultwarden/.env|$BACKUP_BASE/docker/vaultwarden/"
  # smtp-to-telegram
  "$DOCKER_DIR/smtp-to-telegram/compose.yaml|$BACKUP_BASE/docker/smtp-to-telegram/"
  "$DOCKER_DIR/smtp-to-telegram/.env|$BACKUP_BASE/docker/smtp-to-telegram/"
  # adguard
  "$DOCKER_DIR/adguard/compose.yaml|$BACKUP_BASE/docker/adguard/"
  "$DOCKER_DIR/adguard/conf/AdGuardHome.yaml|$BACKUP_BASE/adguard/"
  # gethomepage
  "$DOCKER_DIR/gethomepage/compose.yaml|$BACKUP_BASE/docker/gethomepage/"
  "$DOCKER_DIR/gethomepage/.env|$BACKUP_BASE/docker/gethomepage/"
  "$DOCKER_DIR/gethomepage/config/bookmarks.yaml|$BACKUP_BASE/gethomepage/"
  "$DOCKER_DIR/gethomepage/config/docker.yaml|$BACKUP_BASE/gethomepage/"
  "$DOCKER_DIR/gethomepage/config/services.yaml|$BACKUP_BASE/gethomepage/"
  "$DOCKER_DIR/gethomepage/config/settings.yaml|$BACKUP_BASE/gethomepage/"
  "$DOCKER_DIR/gethomepage/config/widgets.yaml|$BACKUP_BASE/gethomepage/"
  # nginx-proxy-manager (certificates are reissued). server_proxy.conf: real client IP behind Cloudflare Tunnel.
  "$DOCKER_DIR/nginx-proxy-manager/compose.yaml|$BACKUP_BASE/docker/nginx-proxy-manager/"
  "$DOCKER_DIR/nginx-proxy-manager/data/database.sqlite|$BACKUP_BASE/nginx-proxy-manager/"
  "$DOCKER_DIR/nginx-proxy-manager/data/nginx/custom/server_proxy.conf|$BACKUP_BASE/nginx-proxy-manager/custom/"
  # crowdsec + Cloudflare Worker bouncer. Its token (/etc/cloudflared/token-bouncer) is NOT backed up, like
  # cloudflared's: both are reissued from the Cloudflare dashboard.
  "$DOCKER_DIR/crowdsec/compose.yaml|$BACKUP_BASE/docker/crowdsec/"
  "$DOCKER_DIR/crowdsec/.env|$BACKUP_BASE/docker/crowdsec/"
  "$DOCKER_DIR/crowdsec/cloudflare-worker-bouncer.yaml|$BACKUP_BASE/docker/crowdsec/"
  "$DOCKER_DIR/crowdsec/cloudflare-fail-open.sh|$BACKUP_BASE/docker/crowdsec/"
  "$DOCKER_DIR/crowdsec/crowdsec-config/acquis.yaml|$BACKUP_BASE/crowdsec/crowdsec-config/"
  "$DOCKER_DIR/crowdsec/crowdsec-config/notifications/email.yaml|$BACKUP_BASE/crowdsec/crowdsec-config/notifications/"
  "$DOCKER_DIR/crowdsec/crowdsec-config/profiles.yaml|$BACKUP_BASE/crowdsec/crowdsec-config/"
  "$DOCKER_DIR/crowdsec/crowdsec-config/parsers/s01-parse/home-assistant-logs-tz.yaml|$BACKUP_BASE/crowdsec/crowdsec-config/parsers/s01-parse/"
  "$DOCKER_DIR/crowdsec/crowdsec-db/crowdsec.db|$BACKUP_BASE/crowdsec/"
  # docker-socket-proxy (with dockerevents + socat)
  "$DOCKER_DIR/docker-socket-proxy/compose.yaml|$BACKUP_BASE/docker/docker-socket-proxy/"
  "$DOCKER_DIR/docker-socket-proxy/.env|$BACKUP_BASE/docker/docker-socket-proxy/"
  # diun
  "$DOCKER_DIR/diun/compose.yaml|$BACKUP_BASE/docker/diun/"
  "$DOCKER_DIR/diun/.env|$BACKUP_BASE/docker/diun/"
  # postgres-shared (data: backup-postgres.sh)
  "$DOCKER_DIR/postgres-shared/compose.yaml|$BACKUP_BASE/docker/postgres-shared/"
  "$DOCKER_DIR/postgres-shared/postgres.env|$BACKUP_BASE/docker/postgres-shared/"
  # host. The cloudflared token (/etc/cloudflared/token) is NOT backed up: it is reissued from the dashboard.
  "/root/.config/rclone/rclone.conf|$BACKUP_BASE/system/rclone/"
  "/etc/apparmor.d/docker-proxmox|$BACKUP_BASE/system/"
  "/etc/msmtprc|$BACKUP_BASE/system/"
  "/etc/aliases|$BACKUP_BASE/system/"
  "/etc/wireguard/wg0.conf|$BACKUP_BASE/system/"
  "/etc/sanoid/sanoid.conf|$BACKUP_BASE/system/"
  "/etc/systemd/system/cloudflared.service|$BACKUP_BASE/system/"
  "/etc/systemd/system/docker.service.d/override.conf|$BACKUP_BASE/system/docker.service.d/"
)

# Compose secrets (*_FILE): every services/*/secrets/ folder, keeping its 600 permissions.
for d in "$DOCKER_DIR"/*/secrets/; do
  [[ -d "$d" ]] && ENTRIES+=("$d|$BACKUP_BASE/docker/$(basename "${d%/secrets/}")/secrets/")
done

# Crontabs are not files on disk: export them.
mkdir -p "$BACKUP_BASE/system"
crontab -u "$ADMIN_USER" -l > "$BACKUP_BASE/system/crontab-$ADMIN_USER" 2>/dev/null
crontab -l > "$BACKUP_BASE/system/crontab-root" 2>/dev/null

sync_entries "${ENTRIES[@]}"

# The admin user reads the mirror (e.g. to pull copies from another machine).
chown -R "$ADMIN_USER:docker" "$BACKUP_BASE"

create_archive

if [[ $ERRORS -gt 0 ]]; then
  echo "Backup finished with $ERRORS error(s)" >&2
  exit 1
fi
