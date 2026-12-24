#!/usr/bin/env bash
# ./ksv restart [vc|cl|el]
#
# Graceful stop + start. Without an argument the whole node; data is kept. Use it after
# ./ksv configure (new settings or peer table) or to recover a stuck process.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured
case "${1:-}" in
  vc|cl|el)
    step "Restarting $1"
    dc stop "$1" 2>&1 | sed 's/^/    /'
    dc up -d "$1" 2>&1 | sed 's/^/    /' ;;
  "")
    "$KSV_ROOT/scripts/stop.sh"
    "$KSV_ROOT/scripts/start.sh" ;;
  *) die "usage: ./ksv restart [vc|cl|el]" ;;
esac
