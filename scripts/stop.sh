#!/usr/bin/env bash
# ./ksv stop [vc|cl|el] [--down]
#
# Stops the node gracefully: validator client first, then beacon node, then execution
# client (SIGTERM; the execution client gets up to 5 minutes to write its state).
# Chain data, keys and the slashing-protection database are kept.
#   vc       stop only the validator client (the node keeps following the chain)
#   --down   also remove the containers and the bridge-mode network attachment
source "$(dirname "$0")/lib.sh"
ksv_load
need_node
DOWN=0; ONLY=""
for a in "$@"; do case "$a" in --down) DOWN=1 ;; vc|cl|el) ONLY="$a" ;; *) die "unknown option $a" ;; esac; done

if [[ -n "$ONLY" ]]; then
  step "Stopping $ONLY"
  dc stop "$ONLY" 2>&1 | sed 's/^/    /'
else
  step "Stopping node $KSR_NODE (vc -> cl -> el)"
  for s in vc cl el netns; do
    docker inspect "$(container "$s")" >/dev/null 2>&1 && dc stop "$s" 2>&1 | sed 's/^/    /'
  done
  if (( DOWN )); then dc down --remove-orphans 2>&1 | sed 's/^/    /'; fi
fi
for s in el cl vc; do
  c="$(container "$s")"
  docker inspect "$c" >/dev/null 2>&1 || continue
  code="$(docker inspect -f '{{.State.ExitCode}}' "$c")"
  # 0 = clean exit; 143 = ended on the SIGTERM itself (128+15), also graceful. 137 = killed.
  if running "$s"; then info "$s running"
  elif [[ "$code" == 0 || "$code" == 143 ]]; then ok "$s stopped cleanly"
  else warn "$s exited with code $code (./ksv logs $s)"; fi
done
