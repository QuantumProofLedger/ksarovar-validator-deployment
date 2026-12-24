#!/usr/bin/env bash
# ./ksv upgrade VERSION [--source pull|load|build|local]   move to official node release VERSION
# ./ksv upgrade --rollback                                 go back to the version before
#
# Steps: get + verify the new official image and build its kit image (./ksv install) while
# the node keeps running; back up slashing protection and configuration; stop the node
# gracefully (vc -> cl -> el); switch KSR_NODE_VERSION in .env; start it on the new
# image; check health and the versions the processes report. Chain data, keys and the
# slashing-protection database stay where they are.
#
# Read the release notes first: a release may require a coordinated upgrade (a fork at a
# set epoch) or forbid going back (database format changes): docs/UPGRADES.md.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured
HIST="$STATE/upgrade-history"
FROM="$KSR_NODE_VERSION"; TO=""; SRC=(); ROLLBACK=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --rollback) ROLLBACK=1; shift ;;
    --source) SRC=(--source "$2"); shift 2 ;;
    -*) die "unknown option $1" ;;
    *) TO="$1"; shift ;;
  esac
done
if (( ROLLBACK )); then
  [[ -s "$HIST" ]] || die "no upgrade recorded in $HIST"
  read -r _ prev cur _ < <(tail -1 "$HIST")
  [[ "$cur" == "$FROM" ]] || die "the last recorded upgrade went to $cur, but .env runs $FROM; set KSR_NODE_VERSION yourself"
  TO="$prev"
  # The previous release is normally still on this host: use it as it is (verified again).
  docker image inspect "$KSR_NODE_IMAGE_REPO:$TO" >/dev/null 2>&1 && SRC=(--source local)
fi
[[ "$TO" =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]] || die "usage: ./ksv upgrade VERSION | --rollback"
[[ "$TO" != "$FROM" ]] || die "already on $FROM"

step "Upgrade node $KSR_NODE: $FROM -> $TO"
"$KSV_ROOT/scripts/install.sh" --version "$TO" --skip-host-checks ${SRC[@]+"${SRC[@]}"} | sed -n '/==>/p;/ok /p;/WARN/p'
docker image inspect "ksarovar-validator-kit:$TO-$KSV_VERSION" >/dev/null 2>&1 || die "kit image for $TO was not built"

if running el; then
  if has_wallet; then "$KSV_ROOT/scripts/backup.sh" | sed -n '/ok /p'; fi
  "$KSV_ROOT/scripts/stop.sh" | sed 's/^/  /'
fi

# The node version is not part of state/runtime.env: if the configuration was current before this
# edit, it still is afterwards (keeps ./ksv check from asking for a ./ksv configure).
fresh=0; [[ -f "$STATE/runtime.env" && ! "$STATE/runtime.env" -ot "$KSV_ROOT/.env" ]] && fresh=1
python3 -I - "$KSV_ROOT/.env" "$TO" <<'PY'
import re, sys
p, v = sys.argv[1], sys.argv[2]
s = open(p).read()
s, n = re.subn(r"(?m)^KSR_NODE_VERSION=.*$", "KSR_NODE_VERSION=" + v, s)
if n == 0:
    s += "\nKSR_NODE_VERSION=" + v + "\n"
open(p, "w").write(s)
PY
(( ROLLBACK )) && echo "$(date -u +%FT%TZ) $FROM $TO rollback" >> "$HIST" || echo "$(date -u +%FT%TZ) $FROM $TO" >> "$HIST"
(( fresh )) && touch "$STATE/runtime.env"
ok "KSR_NODE_VERSION=$TO in .env"

ksv_load
"$KSV_ROOT/scripts/start.sh" | sed 's/^/  /'
base="${TO%%-*}"
v="$(docker exec -u 10001 "$(container el)" ksarovar version 2>/dev/null | sed -n 's/^Version: //p')"
[[ "$v" == *"ksr$base"* ]] || die "the execution client reports '$v', not release $base. Roll back: ./ksv upgrade --rollback"
ok "running $TO (execution client $v)"
info "watch it for a while: ./ksv status, ./ksv logs. To go back: ./ksv upgrade --rollback"
