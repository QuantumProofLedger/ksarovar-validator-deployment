#!/usr/bin/env bash
# ./ksv check
#
# Read-only health and safety review of this installation: settings, imported network,
# keys and their permissions, secrets kept out of version control, images, and, if the
# node runs, peers / sync / genesis. Exit status 1 if something must be fixed.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node
N="$KSR_NODE"; FAIL=0
bad() { echo "    ${R}FAIL${NC} $*"; FAIL=1; }
perm() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

step "Settings"
[[ "$(perm "$KSV_ROOT/.env")" =~ ^[64]00$ ]] && ok ".env mode $(perm "$KSV_ROOT/.env")" || warn ".env is readable by others (chmod 600 .env)"
is_ipv4 "${P2P_HOST:-}" && ok "P2P_HOST $P2P_HOST" || bad "P2P_HOST is not set to an IPv4 address"
[[ "${KSR_GENESIS_HASH:-}" =~ ^0x[0-9a-fA-F]{64}$ ]] && ok "expected genesis $KSR_GENESIS_HASH" || bad "KSR_GENESIS_HASH not set"
if has_wallet; then is_addr "${FEE_RECIPIENT:-}" && ok "fee recipient $FEE_RECIPIENT" || bad "FEE_RECIPIENT must be set when validators run"; fi
grep -Eq '^(KSR_|FEE|P2P|BIND)[A-Z_]*=.*(PRIVATE|BEGIN|mnemonic)' "$KSV_ROOT/.env" && bad ".env looks like it contains a secret: keys belong in secrets/ only"

step "Network"
if [[ -f "$NETDIR/IMPORTED" ]]; then
  ok "imported: $(tr '\n' ' ' < "$NETDIR/IMPORTED")"
  grep -q "KSV_GENESIS_HASH=$KSR_GENESIS_HASH" "$NETDIR/IMPORTED" || bad "the imported genesis is not KSR_GENESIS_HASH: run ./ksv configure"
else
  bad "no network imported (./ksv configure)"
fi
[[ -f "$STATE/runtime.env" ]] && ok "runtime settings present" || bad "state/runtime.env missing (./ksv configure)"
if [[ -f "$STATE/runtime.env" && "$STATE/runtime.env" -ot "$KSV_ROOT/.env" ]]; then warn ".env changed after the last ./ksv configure"; fi

step "Keys"
[[ -d "$SECRETS" ]] || bad "no secrets folder ($SECRETS)"
if [[ -d "$SECRETS" ]]; then
  [[ "$(perm "$SECRETS")" == 700 ]] && ok "secrets folder mode 0700" || bad "secrets folder must be mode 0700 (chmod 700 $SECRETS)"
  loose="$(find "$SECRETS" -type f \( -perm -g+r -o -perm -o+r \) 2>/dev/null | head -3)"
  [[ -z "$loose" ]] && ok "every secret file is private (0600)" || bad "readable by others: $loose (chmod 600)"
  for f in p2p/node$N/el-nodekey p2p/node$N/el-nodekey-pq p2p/node$N/cl-p2p-key p2p/node$N/cl-p2p-key-pq jwt/node$N.hex; do
    [[ -f "$SECRETS/$f" ]] || bad "missing secrets/$f (./ksv keys init)"
  done
  if has_wallet; then ok "validator wallet present"; else info "no validator wallet (full node)"; fi
  for m in "$SECRETS"/validators/*/mnemonic.txt; do
    [[ -f "$m" ]] && warn "mnemonic of set $(basename "$(dirname "$m")") is on this server: back it up offline, then ./ksv keys remove-mnemonic"
  done
fi
case "$SECRETS" in "$KSV_ROOT"/*) rel="${SECRETS#"$KSV_ROOT"/}"; grep -qxF "/${rel%%/*}/" "$KSV_ROOT/.gitignore" && ok "secrets folder is git-ignored" || bad "secrets folder $rel is inside the repository but not in .gitignore" ;; esac
if git -C "$KSV_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$KSV_ROOT" ls-files | grep -E '(^|/)(secrets|data|state|network|backups)/|(^|/)\.env$|mnemonic|wallet-password|nodekey|p2p-key|\.hex$' || true)"
  [[ -z "$tracked" ]] && ok "no secret or local file is tracked by git" || bad "tracked by git (remove them and rotate the keys): $tracked"
fi

step "Images"
docker image inspect "$KIT_IMAGE" >/dev/null 2>&1 && ok "$KIT_IMAGE (from $(docker image inspect -f '{{index .Config.Labels "io.ksarovar.node-image"}}' "$KIT_IMAGE"))" || bad "$KIT_IMAGE missing (./ksv install)"

if running el; then
  "$KSV_ROOT/scripts/status.sh" --brief | sed -n '/==>/,$p' | grep -v '^==> Node' || true
  peers="$(python3 -c 'import sys; print(int(sys.argv[1],16))' "$(rpc net_peerCount | jget result 2>/dev/null || echo 0x0)")"
  (( peers > 0 )) || bad "execution client has no peers (firewall 30303/tcp? coordinator allowed your IP? docs/TROUBLESHOOTING.md)"
  pc="$(beacon /eth/v1/node/peer_count | jget data connected 2>/dev/null || echo 0)"
  (( pc > 0 )) || bad "beacon node has no peers (firewall 13100/udp? docs/TROUBLESHOOTING.md)"
else
  info "node not running: runtime checks skipped"
fi
echo
(( FAIL )) && { echo "${R}Some checks failed.${NC}"; exit 1; }
echo "${G}All checks passed.${NC}"
