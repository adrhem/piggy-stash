#!/usr/bin/bash
# Removes CrowdSec bans. The Cloudflare Worker bouncer applies the change in ~60 s (KV propagation).
#
#   crowdsec-unban.sh            lists active bans (to find your IP)
#   crowdsec-unban.sh <ip>       removes the bans of that IP
#   crowdsec-unban.sh --all      removes every ban
#
# If a ban locks you out of the services, SSH through Cloudflare Access still works: the Worker only covers
# the published service hostnames.

set -euo pipefail

case "${1:-}" in
  "")    docker exec crowdsec cscli decisions list ;;
  # --all also deletes the local copy of the community list (CAPI); it comes back on the next pull.
  --all) docker exec crowdsec cscli decisions delete --all ;;
  -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' ;;
  *)     docker exec crowdsec cscli decisions delete --ip "$1" ;;
esac
