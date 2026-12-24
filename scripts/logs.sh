#!/usr/bin/env bash
# ./ksv logs [el|cl|vc] [--tail N] [--no-follow]
#
# Container logs (json-file driver, rotated: 10 x 100 MB per process). The clients also
# write their own log files in the data folder: DATA/network/nodeN/logs/{cl,vc}.log.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node
TAIL=200; FOLLOW=(-f); SVC=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    el|cl|vc) SVC+=("$1"); shift ;;
    --tail) TAIL="$2"; shift 2 ;;
    --no-follow) FOLLOW=(); shift ;;
    *) die "usage: ./ksv logs [el|cl|vc] [--tail N] [--no-follow]" ;;
  esac
done
dc logs ${FOLLOW[@]+"${FOLLOW[@]}"} --tail="$TAIL" ${SVC[@]+"${SVC[@]}"}
