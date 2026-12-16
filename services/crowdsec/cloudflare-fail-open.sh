#!/bin/sh
# Sets the CrowdSec Worker bouncer routes to fail open. The bouncer deletes and recreates them on every
# start, and Cloudflare creates them fail closed: if the Workers quota ran out, the services would return
# errors instead of serving unfiltered.
# Limit: polls every INTERVAL s, so after a bouncer restart routes may stay fail closed for up to 10 min.
#
# Usage: cloudflare-fail-open.sh              loop (cloudflare-fail-open service in compose.yaml)
#        cloudflare-fail-open.sh --self-test  tests the JSON filter, no network
set -u

SCRIPT_NAME="crowdsec-cloudflare-worker-bouncer"
INTERVAL="${INTERVAL:-600}"
API="https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID:-}/workers/routes"

# stdin: JSON from the routes API. stdout: "id pattern" of each bouncer route that is fail closed.
# Routes are flat JSON objects; field order does not matter.
closed_routes() {
  tr -d ' \n\r\t' | grep -o '{[^{}]*}' \
    | grep "\"script\":\"$SCRIPT_NAME\"" | grep '"request_limit_fail_open":false' \
    | sed 's/.*"id":"\([^"]*\)".*"pattern":"\([^"]*\)".*/\1 \2/; s/.*"pattern":"\([^"]*\)".*"id":"\([^"]*\)".*/\2 \1/'
}

if [ "${1:-}" = "--self-test" ]; then
  out=$(printf '%s\n' '{"result":[' \
    '{"id":"a1","pattern":"one.example.com/*","script":"crowdsec-cloudflare-worker-bouncer","request_limit_fail_open":false},' \
    '{"request_limit_fail_open": false, "script": "crowdsec-cloudflare-worker-bouncer", "pattern": "two.example.com/*", "id": "b2"},' \
    '{"id":"c3","pattern":"three.example.com/*","script":"crowdsec-cloudflare-worker-bouncer","request_limit_fail_open":true},' \
    '{"id":"d4","pattern":"example.com/*","script":"other-worker","request_limit_fail_open":false}' \
    '],"success":true}' | closed_routes)
  expected=$(printf 'a1 one.example.com/*\nb2 two.example.com/*')
  [ "$out" = "$expected" ] && echo "self-test OK" && exit 0
  printf 'self-test FAILED\ngot:\n%s\nexpected:\n%s\n' "$out" "$expected" >&2; exit 1
fi

[ -n "${CF_ZONE_ID:-}" ] || { echo "CF_ZONE_ID is not set" >&2; exit 1; }
# Token goes to a header file in tmpfs (printf is a builtin), so it never shows in argv.
printf 'Authorization: Bearer %s\n' "$(cat /run/secrets/cf_token)" > /tmp/auth-header || exit 1

while :; do
  if resp=$(curl -sf -H @/tmp/auth-header "$API"); then
    printf '%s' "$resp" | closed_routes | while read -r id pattern; do
      if curl -sf -X PUT -H @/tmp/auth-header -H 'Content-Type: application/json' "$API/$id" \
        -d "{\"pattern\":\"$pattern\",\"script\":\"$SCRIPT_NAME\",\"request_limit_fail_open\":true}" >/dev/null
      then echo "$(date -u +%FT%TZ) fail open: $pattern"
      else echo "$(date -u +%FT%TZ) ERROR updating $pattern" >&2
      fi
    done
  else
    echo "$(date -u +%FT%TZ) ERROR listing routes" >&2
  fi
  sleep "$INTERVAL"
done
