#!/bin/bash
# Rotates the password of the "vaultwarden" role in the shared PostgreSQL and updates
# services/vaultwarden/secrets/database_url (read through DATABASE_URL_FILE).
#
# The password never shows in argv (visible in `ps`) or in the output:
#   - the SQL reaches psql on stdin (printf is a bash builtin),
#   - the file edit receives the password through an environment variable.
#
# backup-vaultwarden.sh is not affected: it connects through the local socket with trust.
# If it fails halfway, run it again: it generates a new password and applies everything.
set -euo pipefail
umask 077

VW_DIR="${VW_DIR:-$(realpath "$(dirname "$0")/../services/vaultwarden")}"
URL="$VW_DIR/secrets/database_url"
BAK="$URL.bak.$(date +%Y%m%d%H%M%S)"

cp -p "$URL" "$BAK"
echo "backup: $BAK (delete it once Vaultwarden works)"

PW=$(openssl rand -hex 32)   # hex: no escaping needed in the URL or in SQL
export PW

# 1. PostgreSQL
db_user=$(docker exec db printenv POSTGRES_USER)
printf "ALTER ROLE vaultwarden PASSWORD '%s';\n" "$PW" \
  | docker exec -i db psql -U "$db_user" -d postgres -v ON_ERROR_STOP=1 -q
echo "ALTER ROLE ok"

# 2. Secret file: replace only the password inside the URL
python3 -I - "$URL" <<'PY'
import os, re, sys
path = sys.argv[1]
pw = os.environ["PW"]
s = open(path).read()
new, n = re.subn(r'^(postgresql://vaultwarden:)[^@]+(@)',
                 lambda m: m.group(1) + pw + m.group(2), s)
if n != 1:
    sys.exit(f"PostgreSQL URL not found ({n} matches)")
open(path, "w").write(new)
print("secrets/database_url updated")
PY
unset PW

# 3. Recreate the container so it reads the new file
cd "$VW_DIR"
docker compose up -d --force-recreate vaultwarden
echo "Check: docker inspect -f '{{.State.Health.Status}}' vaultwarden"
