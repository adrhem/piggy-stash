# Storage layout

| Path | Disk | Contents |
|:--|:--|:--|
| `/` | NVMe | OS, Docker, service folders |
| `/srv/postgres` | NVMe | PostgreSQL data (outside `/var/lib/docker`) |
| `/mnt/hdd-data` | HDD, ZFS pool `hdd-data` | Photos, media, backups |

## Pool

Single disk: ZFS detects bit rot but cannot repair it. Use the disk's `/dev/disk/by-id/` path.

```sh
sudo zpool create -o ashift=12 \
  -O compression=lz4 -O atime=off -O xattr=sa -O acltype=posix \
  -O mountpoint=/mnt/hdd-data hdd-data /dev/disk/by-id/<disk>
```

## Folders

| Path | Owner | Mode | Used by |
|:--|:--|:--|:--|
| `/mnt/hdd-data/photos/immich` | `admin:docker` | `2775` | Immich (`UPLOAD_LOCATION`) |
| `/mnt/hdd-data/multimedia` | `admin:docker` | `2775` | Jellyfin |
| `/mnt/hdd-data/backups` | `admin:docker` | `2770` | `backup-rsync.sh` mirror |
| `/mnt/hdd-data/backups-archives` | `admin:docker` | `2770` | Daily encrypted archives |
| `/mnt/hdd-data/.homepage-stat` | `admin:docker` | `2555` | Homepage disk widget (empty) |
| `/srv/homepage-disk-stats/hdd-data` | `root:root` | `755` | Homepage disk widget |
| `/srv/postgres` | set by the container | `700` | PostgreSQL |

`backups` and `backups-archives` keep "other" out of new files too:

```sh
sudo setfacl -d -m o::--- /mnt/hdd-data/backups /mnt/hdd-data/backups-archives
```
