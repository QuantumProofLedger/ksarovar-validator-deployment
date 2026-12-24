#!/usr/bin/env bash
# ./ksv resync [el|all]
#
# Deletes this node's chain data and syncs it again from the peers, KEEPING the
# validator's slashing-protection database (data/network/nodeN/vc) and every key.
#   el    execution data only (state lost after a hard power-off: "missing trie node")
#   all   execution and beacon data (default)
# Never delete the whole data folder to "fix" a node: that also deletes the
# slashing-protection database, and a validator without it can sign something it
# already signed differently (slashing).
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured; need_kit
N="$KSR_NODE"; WHAT="${1:-all}"
case "$WHAT" in el) DIRS="el/ksarovar el/ksarovar.ipc" ;; all) DIRS="el cl" ;; *) die "usage: ./ksv resync [el|all]" ;; esac
confirm "Delete node $N's ${WHAT/all/execution and beacon} chain data and sync again (keys and slashing protection kept)?" || die "cancelled"
"$KSV_ROOT/scripts/stop.sh"
step "Deleting chain data ($DIRS)"
# Delete as the node user, which owns the data folder.
tool --as-node -v "$DATA:/data" -- "cd /data/network/node$N 2>/dev/null || exit 0; rm -rf $DIRS; ls"
ok "deleted; slashing-protection database kept"
"$KSV_ROOT/scripts/start.sh"
