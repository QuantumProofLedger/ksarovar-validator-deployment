#!/usr/bin/env bash
# ./ksv register [--set SET] [--keystore FILE --password-file FILE] [--rpc URL --beacon URL] [--yes]
#
# Registers your validators with the network: sends the deposits (32 KSR each) to the
# deposit contract with the OFFICIAL scripts/deposit.sh, which checks the chain ID, the
# deposit contract code, the fork version of the deposit data, that no key is already a
# validator and the payer's balance before it signs (ML-DSA-44, ksr-wallet) and sends.
# The beacon chain then picks the deposits up from the execution blocks (EIP-6110) and
# activates the validators (docs/REGISTRATION.md).
#
# Payer: secrets/operator (./ksv keys operator) unless --keystore/--password-file are given.
# RPC / beacon API: this node (it must be synced), or --rpc/--beacon of a node you trust.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured; need_kit
N="$KSR_NODE"
KS="$SECRETS/operator/keystore.json"; PW="$SECRETS/operator/password.txt"
RPC=""; BEACON=""; YES=(); SET="node$KSR_NODE"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --keystore) KS="$(abspath "$2")"; shift 2 ;;
    --password-file) PW="$(abspath "$2")"; shift 2 ;;
    --rpc) RPC="$2"; shift 2 ;;
    --beacon) BEACON="$2"; shift 2 ;;
    --yes) YES=(--yes); shift ;;
    --set) SET="$2"; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
[[ "${KSV_YES:-0}" == 1 ]] && YES=(--yes)
[[ "$SET" =~ ^[A-Za-z0-9_-]+$ ]] || die "invalid set name $SET"
DEP="$STATE/validators/deposits/$SET.json"
[[ -f "$DEP" ]] || die "no deposit data ($DEP): run ./ksv keys validator COUNT (or keys add SET COUNT) first"
[[ -f "$KS" && -f "$PW" ]] || die "no payer keystore: ./ksv keys operator, or --keystore FILE --password-file FILE"

step "Before sending"
if [[ -z "$RPC" ]]; then
  running el && running cl || die "the node is not running: ./ksv start (or give --rpc and --beacon of a trusted node)"
  s="$(beacon /eth/v1/node/syncing)"
  [[ "$(echo "$s" | jget data is_syncing 2>/dev/null)" == False ]] || die "the beacon node is still syncing ($(echo "$s" | jget data sync_distance 2>/dev/null || echo ?) slots behind): wait until ./ksv status says synced"
  [[ "$(echo "$s" | jget data is_optimistic 2>/dev/null)" == False ]] || die "the execution client is still syncing (optimistic head): wait a little"
  g="$(rpc eth_getBlockByNumber '["0x0",false]' | jget result hash)"
  [[ "$(echo "$g" | tr '[:upper:]' '[:lower:]')" == "$(echo "$KSR_GENESIS_HASH" | tr '[:upper:]' '[:lower:]')" ]] || die "this node runs genesis $g, not $KSR_GENESIS_HASH"
  ok "own node synced, genesis $KSR_GENESIS_HASH"
  NET=(--net node); RPC=http://127.0.0.1:8545; BEACON=http://127.0.0.1:3500
else
  [[ -n "$BEACON" ]] || die "--rpc needs --beacon too (deposit.sh checks the keys are not validators yet)"
  NET=(--net host); info "using RPC $RPC and beacon API $BEACON"
fi
has_wallet || warn "no validator wallet on this machine: run the keys on exactly one node before they are activated"

# The payer keystore may live outside secrets/: mount it read-only.
step "Sending deposits (official scripts/deposit.sh)"
tool "${NET[@]}" --tty -v "$KS:/payer/keystore.json:ro" -v "$PW:/payer/password.txt:ro" -- \
  "/opt/ksarovar/scripts/deposit.sh /profile/validators/deposits/$SET.json --rpc $RPC --beacon $BEACON \
   --keystore /payer/keystore.json --password-file /payer/password.txt ${YES[*]-}"
echo
echo "Activation takes about 1-1.5 hours. Follow it with ./ksv status (docs/REGISTRATION.md)."
