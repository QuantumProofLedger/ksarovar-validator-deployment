#!/usr/bin/env bash
# End-to-end test of the whole operator journey against a LOCAL Ksarovar network: the
# core's Docker network (deploy/docker/ksarovar-docker.sh up) on the Docker network
# ksarovar-p2p. Nothing here touches a real network.
#
#   tests/e2e-local.sh --core DIR [--node N] [--ip 172.31.88.X] [--validators K]
#                      [--checkpoint URL] [--wait-active] [--keep] [--work DIR]
#
#   --core DIR      core checkout whose Docker network is running (and whose dev account
#                   funds the test operator: devnet only)
#   --node N        node number for the test node (default 6)
#   --ip ADDR       its address on ksarovar-p2p (default 172.31.88.(10+N))
#   --validators K  validators to register (default 1; 0 = full node only)
#   --checkpoint URL  start the beacon node from this trusted beacon API's finalized checkpoint
#                   (KSR_CHECKPOINT_SYNC_URL) instead of syncing from genesis
#   --wait-active   wait until the validators are active_ongoing and earn (~1-1.5 h)
#   --keep          leave the test node running (default: stop it and remove its containers)
#
# Steps (each prints PASS/FAIL): coordinator bundle -> fresh copy of this repository ->
# install -> operator account -> configure (all verifications) -> keys -> start -> sync,
# peers on both layers, same block hashes as a genesis node -> fund (dev account) ->
# validator keys -> register (official deposit.sh) -> deposits seen by the beacon chain ->
# graceful restart keeps data -> backup (slashing protection) -> [activation] -> stop.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE=""; NODE=6; IP=""; VALS=1; WAIT=0; KEEP=0; WORK=""; CP=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --core) CORE="$(cd "$2" && pwd)"; shift 2 ;;
    --node) NODE="$2"; shift 2 ;;
    --ip) IP="$2"; shift 2 ;;
    --validators) VALS="$2"; shift 2 ;;
    --wait-active) WAIT=1; shift ;;
    --checkpoint) CP="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    --work) WORK="$2"; shift 2 ;;
    *) sed -n '2,27p' "$0"; exit 1 ;;
  esac
done
[[ -x "$CORE/deploy/docker/ksarovar-docker.sh" ]] || { echo "--core must be a core checkout with deploy/docker" >&2; exit 1; }
IP="${IP:-172.31.88.$((10 + NODE))}"
WORK="${WORK:-$ROOT/.build/e2e-node$NODE}"
PASS=0; FAIL=0
pass() { echo "  PASS  $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
need() { if eval "$2" >/dev/null 2>&1; then pass "$1"; else fail "$1"; echo "        ($2)"; summary; exit 1; fi; }
summary() { echo; echo "$PASS passed, $FAIL failed"; }
setenv() { python3 -I - "$D/.env" "$1" "$2" <<'PY'
import re, sys
p, k, v = sys.argv[1:4]; s = open(p).read()
s, n = re.subn(rf"(?m)^{k}=.*$", f"{k}={v}", s)
open(p, "w").write(s if n else s + f"\n{k}={v}\n")
PY
}
rpc_core() { curl -s -m 5 -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" http://127.0.0.1:8545; }
j() { python3 -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1:]: d=d[k]
print(d)' "$@"; }

echo "Network under test"
need "core Docker network answers on 127.0.0.1:8545" '[[ "$(rpc_core eth_chainId | j result)" == 0x22c1 ]]'
GH="$(rpc_core eth_getBlockByNumber '["0x0",false]' | j result hash)"
need "Docker network ksarovar-p2p exists" 'docker network inspect ksarovar-p2p'

echo "Coordinator: publish the bundle"
rm -rf "$WORK"; mkdir -p "$WORK"
"$ROOT/coordinator/make-bundle.sh" --core "$CORE" --peers "$CORE/deploy/docker/generated/p2p.json" --out "$WORK/network.tar.gz" > "$WORK/bundle.log"
BSUM="$(sed -n 's/^ *BUNDLE_SHA256=//p' "$WORK/bundle.log")"
need "bundle created, no secrets inside" '[[ -n "$BSUM" ]] && grep -q "no keys, passwords" "$WORK/bundle.log"'

echo "Operator: fresh copy of validator-deployment"
D="$WORK/validator-deployment"; mkdir -p "$D"
(cd "$ROOT" && tar -cf - --exclude ./.build --exclude ./.env --exclude ./secrets --exclude ./data --exclude ./state \
   --exclude ./network --exclude ./backups --exclude ./downloads .) | tar -xf - -C "$D"
cd "$D"
need "install (official image verified, kit image built)" 'KSV_YES=1 ./ksv install --source local --skip-host-checks'
setenv KSR_NODE "$NODE"; setenv KSR_NETWORK_MODE bridge; setenv KSR_BRIDGE_IP "$IP"; setenv P2P_HOST "$IP"
setenv KSR_RPC_ADDRESS 0.0.0.0; setenv KSR_RPC_HOST_PORT $((18545 + NODE)); setenv KSR_NODE_IMAGE_SOURCE local
setenv KSR_NETWORK_BUNDLE "$WORK/network.tar.gz"; setenv KSR_NETWORK_BUNDLE_SHA256 "$BSUM"; setenv KSR_GENESIS_HASH "$GH"
setenv KSR_EL_MEMORY 1g; setenv KSR_CL_MEMORY 1536m; setenv KSR_VC_MEMORY 512m
[[ -n "$CP" ]] && setenv KSR_CHECKPOINT_SYNC_URL "$CP"
need "operator account" './ksv keys operator'
OPADDR="$(./ksv keys operator | sed -n 's/.*address \(0x[0-9a-fA-F]*\).*/\1/p' | head -1)"
setenv FEE_RECIPIENT "$OPADDR"
need "configure: bundle, network ID, ksr-check, genesis hash" './ksv configure'
need "node keys (identity + Engine API secret)" './ksv keys init'
need "secret files are 0600 in a 0700 folder" '[[ -z "$(find secrets -type f -perm -g+r)" && -z "$(find secrets -type d -perm -g+r)" ]]'

echo "Start and sync"
need "start (el, cl healthy)" './ksv start'
for _ in $(seq 1 60); do
  s="$(./ksv status --brief 2>/dev/null || true)"; grep -q ", synced" <<<"$s" && grep -q "block [1-9]" <<<"$s" && break; sleep 10
done
need "beacon node synced, execution client imported blocks" 'grep -q ", synced" <<<"$s" && grep -q "block [1-9]" <<<"$s"'
need "genesis is the announced one" 'grep -q "genesis $GH (as announced)" <<<"$s"'
need "peers on the execution layer" 'grep -Eq "block [0-9]+, [1-9] peer" <<<"$s"'
need "peers on the beacon layer" 'grep -Eq "^    [1-9] peer" <<<"$s"'
H="$(rpc_core eth_blockNumber | j result)"; H=$(( H - 2 ))
mine="$(./ksv compose exec -T -u 10001 el curl -s -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockByNumber\",\"params\":[\"$(printf '0x%x' "$H")\",false]}" http://127.0.0.1:8545 | j result hash)"
theirs="$(rpc_core eth_getBlockByNumber "[\"$(printf '0x%x' "$H")\",false]" | j result hash)"
need "block $H has the same hash as on genesis node 1" '[[ -n "$mine" && "$mine" == "$theirs" ]]'

if (( VALS > 0 )); then
  echo "Validator registration"
  amount=$(( VALS * 32 + 2 ))
  (cd "$CORE" && HOME="$CORE/.toolchain/home" bin/ksr-wallet send --dev dev --keys-file secrets/devnet-private-keys.env \
     --rpc http://127.0.0.1:8545 --to "$OPADDR" --value "${amount}ksr" --json > "$WORK/fund.json")
  need "operator funded with $amount KSR (devnet dev account)" 'grep -q "\"status\": *\"0x1\"" "$WORK/fund.json" || python3 -c "import json,sys; sys.exit(0 if json.load(open(\"$WORK/fund.json\"))[\"status\"] in (\"0x1\",1) else 1)"'
  need "validator keys (official validator-keys.sh)" 'KSV_YES=1 ./ksv keys validator '"$VALS"
  need "deposit data: ML-DSA-44 keys, 32 KSR, Ksarovar fork" 'python3 -c "import json,sys; d=json.load(open(\"state/validators/deposits/node$NODE.json\")); sys.exit(0 if len(d)==$VALS and all(len(x[\"pubkey\"].removeprefix(\"0x\"))==2624 and int(x[\"amount\"])==32000000000 for x in d) else 1)"'
  need "validator client starts" './ksv start'
  need "register (official deposit.sh)" 'KSV_YES=1 ./ksv register --yes'
  for _ in $(seq 1 30); do st="$(./ksv status 2>/dev/null || true)"; grep -qE "pending|active" <<<"$st" && break; sleep 10; done
  need "the beacon chain sees the deposits" 'grep -qE "pending deposit|pending_|active_" <<<"$st"'
fi

echo "Operations"
blk="$(./ksv status --brief | sed -n 's/.*block \([0-9]*\),.*/\1/p')"
need "graceful restart" './ksv restart'
need "chain data kept across the restart" '[[ "$(docker logs "ksv-node$NODE-el-1" 2>&1 | grep "Loaded most recent local block" | tail -1 | sed -n "s/.*number=\([0-9]*\).*/\1/p")" -ge "${blk:-1}" ]]'
if (( VALS > 0 )); then
  need "backup: slashing protection exported" 'KSV_YES=1 ./ksv backup && ls backups/slashing-protection-*.json'
fi
need "./ksv check" './ksv check'

if (( WAIT && VALS > 0 )); then
  echo "Activation (this takes about 1-1.5 hours)"
  for _ in $(seq 1 120); do st="$(./ksv status 2>/dev/null || true)"; grep -q active_ongoing <<<"$st" && break; sleep 60; done
  need "validators active_ongoing" 'grep -q active_ongoing <<<"$st"'
  b1="$(grep -m1 active_ongoing <<<"$st" | awk '{print $4}')"; sleep 900
  b2="$(./ksv status | grep -m1 active_ongoing | awk '{print $4}')"
  need "balance grows ($b1 -> $b2)" 'python3 -c "import sys; sys.exit(0 if float(\"$b2\") > float(\"$b1\") else 1)"'
fi

if (( ! KEEP )); then
  echo "Clean up"
  need "stop and remove the test node" './ksv stop --down'
fi
summary
(( FAIL == 0 ))
