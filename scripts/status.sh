#!/usr/bin/env bash
# ./ksv status [--brief]
#
# Containers and health, versions, peers on both layers, sync, finality, the genesis
# hash the node really runs, and (with validator keys) the validators' life cycle
# through the official scripts/validator-status.sh.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured
BRIEF=0; [[ "${1:-}" == --brief ]] && BRIEF=1
N="$KSR_NODE"

step "Node $N ($KIT_IMAGE)"
for s in el cl vc; do
  c="$(container "$s")"
  if docker inspect "$c" >/dev/null 2>&1; then
    st="$(docker inspect -f '{{.State.Status}}{{if .State.Health}} ({{.State.Health.Status}}){{end}}, restarts {{.RestartCount}}, since {{.State.StartedAt}}' "$c")"
    printf '    %-3s %s\n' "$s" "${st%%.*}"
  else
    printf '    %-3s %s\n' "$s" "not created"
  fi
done
running el || { info "the node is not running (./ksv start)"; exit 0; }

hex() { python3 -c 'import sys; print(int(sys.argv[1],16))' "$1"; }
r_block="$(rpc eth_blockNumber | jget result 2>/dev/null || echo)"
r_peers="$(rpc net_peerCount | jget result 2>/dev/null || echo)"
r_cid="$(rpc eth_chainId | jget result 2>/dev/null || echo)"
g="$(rpc eth_getBlockByNumber '["0x0",false]' | jget result hash 2>/dev/null || echo)"
step "Execution layer"
[[ -n "$r_cid" ]] && info "network ID $(hex "$r_cid")" || warn "RPC not answering"
[[ -n "$r_block" ]] && info "block $(hex "$r_block"), $(hex "${r_peers:-0x0}") peer(s)"
if [[ -n "$g" ]]; then
  if [[ "$(echo "$g" | tr '[:upper:]' '[:lower:]')" == "$(echo "$KSR_GENESIS_HASH" | tr '[:upper:]' '[:lower:]')" ]]; then ok "genesis $g (as announced)"; else warn "genesis $g is NOT KSR_GENESIS_HASH $KSR_GENESIS_HASH"; fi
fi

if running cl; then
  step "Beacon chain"
  sync="$(beacon /eth/v1/node/syncing || true)"
  fin="$(beacon /eth/v1/beacon/states/head/finality_checkpoints || true)"
  pc="$(beacon /eth/v1/node/peer_count || true)"
  python3 -I - "$sync" "$fin" "$pc" <<'PY' || true
import json, sys
def j(s):
    try: return json.loads(s)["data"]
    except Exception: return None
s, f, p = (j(x) for x in sys.argv[1:4])
if s: print(f"    head slot {s['head_slot']}, sync distance {s['sync_distance']}, " + ("SYNCING" if s["is_syncing"] else "synced") + (", optimistic" if s.get("is_optimistic") else "") + (", EXECUTION CLIENT OFFLINE" if s.get("el_offline") else ""))
if p: print(f"    {p['connected']} peer(s)")
if f: print(f"    justified epoch {f['current_justified']['epoch']}, finalized epoch {f['finalized']['epoch']}")
PY
fi
(( BRIEF )) && exit 0

step "Versions"
docker exec -u 10001 "$(container el)" sh -c 'echo "    EL $(ksarovar version | sed -n "s/^Version: //p")"; echo "    CL $(HOME=/tmp ksarovar-beacon --version | head -1 | cut -d" " -f3)"' 2>/dev/null || true

# Every set whose keys run here: nodeN, and the sets imported into node N.
sets=()
[[ -f "$STATE/validators/deposits/node$N.json" ]] && sets+=("/profile/validators/deposits/node$N.json")
for m in "$SECRETS"/validators/*/IMPORTED_INTO; do
  [[ -f "$m" ]] && grep -q "^node$N " "$m" && { s="$(basename "$(dirname "$m")")"; [[ -f "$STATE/validators/deposits/$s.json" ]] && sets+=("/profile/validators/deposits/$s.json"); }
done
if [[ ${#sets[@]} -gt 0 ]] && running cl; then
  step "Validators (official scripts/validator-status.sh)"
  tool --net node -- "/opt/ksarovar/scripts/validator-status.sh ${sets[*]} --beacon http://127.0.0.1:3500" 2>&1 | sed 's/^/    /' || true
  running vc || warn "validator wallet present but the validator client is not running"
fi
