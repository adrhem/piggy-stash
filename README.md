# piggy-stash

Self-hosted home server on one low-power node behind CGNAT. Docker Compose services, two remote access routes, layered backups. Reference implementation of a master's thesis (Maestría en Cómputo Aplicado, Universidad de Guadalajara).

## Architecture

| Plane | Components |
|:--|:--|
| Data | Vaultwarden, Immich, Jellyfin, Home Assistant, PostgreSQL (shared) |
| Management | Docker, docker-socket-proxy, fail2ban, CrowdSec, Homepage, DockerEvents, smtp-to-telegram, Diun, backup scripts |
| Exposure | Nginx Proxy Manager, AdGuard Home, Cloudflare Tunnel (route A), WireGuard to a VPS (route B) |

| Route | Path | TLS ends at |
|:--|:--|:--|
| A | Client → Cloudflare → `cloudflared` (outbound) → NPM `:80` | Cloudflare (`cloudflared` → NPM is plain HTTP inside the host) |
| B | Client → VPS `:443` → WireGuard (outbound from home) → NPM | NPM (the VPS forwards TCP, never decrypts) |

## Layout

```text
host/       Host configuration (AppArmor, systemd, SSH, fail2ban, sanoid, msmtp, cron, ZFS, WireGuard)
services/   One folder per Compose project: compose.yaml, *.example templates, files/ to copy before first start
scripts/    Backups and maintenance; scripts/measure: thesis measurement instruments
vps/        Route B, VPS side
```

`.gitignore` is an allowlist: `.env`, `secrets/` and runtime data inside a checkout are never tracked. Enable the secret scan hook once per clone:

```sh
git config core.hooksPath .githooks
```

## Requirements

| Item | Notes |
|:--|:--|
| Debian 13 | Reference host runs the Proxmox VE kernel for native ZFS |
| Docker Engine + Compose plugin | From Docker's apt repository |
| Host packages | `zfsutils-linux sanoid rsync rclone gnupg pass msmtp-mta fail2ban apparmor` |
| `cloudflared` | Cloudflare's apt repository (route A) |
| `wireguard-tools` | Route B only, on both ends |
| Intel iGPU | Quick Sync for Immich and Jellyfin (`/dev/dri`) |
| Accounts | Cloudflare (domain, Tunnel, Access, Workers), Google Drive (offsite), Telegram bot (alerts), Bitwarden push ID |

## Install

Clone to `/opt/piggy-stash` (paths in `host/cron` assume it). Run in this order.

### 1. Host

| Step | Source | Command / target |
|:--|:--|:--|
| ZFS pool and folders | `host/zfs/layout.md` | see file |
| AppArmor profile | `host/apparmor/docker-proxmox` | `/etc/apparmor.d/`, then `sudo apparmor_parser -r /etc/apparmor.d/docker-proxmox` |
| Docker waits for ZFS | `host/systemd/docker.service.d/override.conf` | `/etc/systemd/system/docker.service.d/` |
| SSH hardening | `host/ssh/sshd_config.d/10-hardening.conf` | `/etc/ssh/sshd_config.d/` (set `AllowUsers`) |
| fail2ban | `host/fail2ban/jail.local` | `/etc/fail2ban/` (set `ignoreip`) |
| Snapshots | `host/sanoid/sanoid.conf` | `/etc/sanoid/` |
| Mail to Telegram | `host/msmtp/` | `/etc/msmtprc`, append to `/etc/aliases` |
| Route A | `host/systemd/cloudflared.service` | `/etc/systemd/system/`; token in `/etc/cloudflared/token` (root 600) |

```sh
sudo systemctl daemon-reload
```

### 2. Shared Docker networks

```sh
docker network create postgres-net
docker network create docker-socket-proxy-net
```

### 3. Prepare each service

In every `services/<name>/`:

```sh
cp .env.example .env               # then edit; postgres-shared: cp postgres.env.example postgres.env
cp -rn files/. . 2>/dev/null       # config files, where the folder exists
chmod 600 .env
```

| Secret file | Service | Content |
|:--|:--|:--|
| `postgres-shared/secrets/postgres_password` | db | Superuser password (only read on an empty cluster) |
| `immich/secrets/db_password` | Immich | Password of the `immich` role |
| `vaultwarden/secrets/database_url` | Vaultwarden | `postgresql://vaultwarden:<password>@db:5432/vaultwarden` |
| `vaultwarden/secrets/push_installation_key` | Vaultwarden | From https://bitwarden.com/host |
| `/etc/cloudflared/token` | cloudflared | Tunnel token (root 600) |
| `/etc/cloudflared/token-bouncer` | CrowdSec bouncer | Cloudflare API token: Workers, KV, Zone (root 600) |

`secrets/` folders: owner admin, mode `700`; files `600`.

### 4. Start order

| # | Service | Depends on |
|:--|:--|:--|
| 1 | `docker-socket-proxy` | `docker-socket-proxy-net` |
| 2 | `smtp-to-telegram` | — |
| 3 | `adguard` | — |
| 4 | `postgres-shared` | `postgres-net` |
| 5 | `vaultwarden` | db; creates volume `vaultwarden-data` |
| 6 | `immich` | db |
| 7 | `jellyfin`, `home-assistant` | — |
| 8 | `nginx-proxy-manager` | — |
| 9 | `crowdsec` | NPM logs, `vaultwarden-data`, socket proxy |
| 10 | `gethomepage`, `diun` | socket proxy |

```sh
cd /opt/piggy-stash/services/<name> && docker compose up -d
```

### 5. Databases (fresh install only)

Skip when restoring from `pg_dumpall`: the dump recreates roles and databases. Immich's role is not a superuser, so the admin creates its extensions.

```sh
docker exec -it db psql -U <POSTGRES_USER> -d postgres
```

```sql
CREATE ROLE immich LOGIN;
\password immich
CREATE DATABASE immich OWNER immich;
CREATE ROLE vaultwarden LOGIN;
\password vaultwarden
CREATE DATABASE vaultwarden OWNER vaultwarden;
\c immich
CREATE EXTENSION vchord CASCADE;
CREATE EXTENSION earthdistance CASCADE;
CREATE EXTENSION pg_trgm;
CREATE EXTENSION unaccent;
CREATE EXTENSION "uuid-ossp";
```

### 6. Settings kept outside this repository

| Where | Setting |
|:--|:--|
| Cloudflare Tunnel | Published application per service: `<service>.example.com` → `http://<server-LAN-IP>` (NPM port 80) |
| Cloudflare Tunnel | Private CIDR routes for the LAN, used by WARP clients (admin access, SSH) |
| Cloudflare Access | Policy limited to the admin's email |
| NPM | Proxy host per service: `<service>.example.com` → `http://172.17.0.1:<port>` (see Ports); Let's Encrypt certificate, HTTP/2 on every host, WebSockets where needed |
| Jellyfin | Networking → Known proxies: `172.16.0.0/12` (else CrowdSec sees the Docker network, not the client) |
| CrowdSec | `docker exec crowdsec cscli bouncers add cloudflare-worker-bouncer` → `API_KEY` in `crowdsec/.env`; copy `cloudflare-worker-bouncer.yaml.example` |
| AdGuard Home, Homepage, Home Assistant | First-run wizard / own YAML |

### 7. Backups

```sh
sudo crontab -e   # and crontab -e as the admin user; see host/cron/crontab.example
```

Store in `pass` (root): `tar_archive_pass`, `rclone_config_pass`. Admin user: `backups/vaultwarden`. Keep a copy of the GPG key and the password store **off the server**: without them no backup can be decrypted.

## Ports

| Service | Bind | Port |
|:--|:--|:--|
| SSH | all | 22 |
| AdGuard Home DNS | all | 53 |
| NPM | all | 80, 443 |
| NPM admin | `172.17.0.1` | 81 |
| Immich | `172.17.0.1` | 2283 |
| smtp-to-telegram | `172.17.0.1` | 2525 |
| Homepage | `172.17.0.1` | 3001 |
| Vaultwarden | `172.17.0.1` | 6969 |
| AdGuard Home UI | `172.17.0.1` | 8069 |
| CrowdSec LAPI | `172.17.0.1` | 8085 |
| Jellyfin | `172.17.0.1` | 8096 |
| Home Assistant | `172.17.0.1` | 8123 |

No router port forwarding: CGNAT. Everything on `172.17.0.1` is reached only through NPM.

## Backups

| Level | What | Where | When | Kept | Script |
|:--|:--|:--|:--|:--|:--|
| 0 | Data pool | ZFS snapshots | Daily | 7 days | sanoid |
| 1 | Vaultwarden DB + `/data` | `backups/vaultwarden` (encrypted zip) | 00:00 | 7 days | `backup-vaultwarden.sh` |
| 1 | All PostgreSQL databases and roles | `backups/postgres` | 01:30 | 14 days | `backup-postgres.sh` |
| 1 | Configs, `.env`, secrets, service data, host config | `backups/` mirror + `backups-archives/*.tar.gz.gpg` | 02:00 | 7 days | `backup-rsync.sh` |
| 2 | Archives + Immich photos | Google Drive (rclone crypt) | After level 1 | Mirror | `backup-rclone.sh` |

Not backed up: Jellyfin media, container images, caches, thumbnails, Cloudflare tokens (reissued from the dashboard).

## Restore order

| # | Step |
|:--|:--|
| 0 | Freeze: read-only diagnosis, `zfs snapshot hdd-data@pre-restore-YYYYMMDD` |
| 1 | Host: packages and `host/` files; restore `pass` and the GPG key |
| 2 | Docker running; create the external networks |
| 3 | Access: AdGuard Home, NPM, cloudflared |
| 4 | `postgres-shared`; if `/srv/postgres` is lost: `gunzip -c pg_dumpall.YYYYMMDD.sql.gz \| docker exec -i db psql -U <POSTGRES_USER> -d postgres` |
| 5 | Vaultwarden (`backup-vaultwarden.sh restore <file.zip>`), Immich (photos stay on ZFS) |
| 6 | Remaining services, one at a time, each `healthy` before the next |
| 7 | Verify: `docker ps` health, external access from mobile data, a cron test mail, no new `DENIED` in `journalctl -k` |
| 8 | Rotate any secret shown on screen (`rotate-vaultwarden-db-pw.sh`, tunnel token) |

## Route B (WireGuard)

| File | Host |
|:--|:--|
| `host/wireguard/wg0.conf.example` | Home → `/etc/wireguard/wg0.conf`; the tunnel only reaches port 443 |
| `host/systemd/wg-quick@wg0.service.d/override.conf` | Home: starts after Docker (rules in `DOCKER-USER`) |
| `vps/wireguard/wg0.conf.example` | VPS → `/etc/wireguard/wg0.conf`; cloud firewall: 51820/udp, 443/tcp, SSH |

```sh
sudo systemctl enable --now wg-quick@wg0
```

Known limit: the VPS masquerades, so NPM and CrowdSec see every route B client as `10.0.0.1`.

## Measurement

`scripts/measure` holds the thesis instruments (Spanish, as cited): `cgroup-sample.py` (memory/CPU/swap per cgroup, one sample per minute), `cgroup-analyze.py` (management plane totals, `--self-test`), `socket-abuse-test.js` (docker-socket-proxy allowlist test).

## License

MIT
