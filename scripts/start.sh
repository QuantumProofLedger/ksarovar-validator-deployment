#!/usr/bin/env bash
# ./ksv start [--no-validator] [--no-wait]
#
# Starts the node: execution client, then beacon node (once the EL is healthy), then the
# validator client (once the beacon node is healthy; only if a validator wallet exists).
# Restart policy unless-stopped: Docker restarts crashed processes and starts the node
# again after a reboot (enable the Docker service: systemctl enable docker).
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured; need_kit
NOVC=0; WAIT=1
for a in "$@"; do case "$a" in --no-validator) NOVC=1 ;; --no-wait) WAIT=0 ;; *) die "unknown option $a" ;; esac; done
N="$KSR_NODE"

step "Pre-start checks"
for f in "p2p/node$N/el-nodekey" "p2p/node$N/el-nodekey-pq" "p2p/node$N/cl-p2p-key" "p2p/node$N/cl-p2p-key-pq" "jwt/node$N.hex"; do
  [[ -f "$SECRETS/$f" ]] || die "missing secrets/$f: run ./ksv keys init"
done
[[ "$(stat -c %a "$SECRETS" 2>/dev/null || stat -f %Lp "$SECRETS")" == 700 ]] || { chmod 700 "$SECRETS"; warn "secrets folder permissions reset to 0700"; }
ok "node identity and Engine API secret present"
[[ -f "$STATE/my-peer.json" ]] || die "state/my-peer.json missing: run ./ksv keys p2p"
python3 -I - "$STATE/my-peer.json" "$STATE/runtime.env" <<'PY' || die "P2P_HOST changed since ./ksv keys p2p: run ./ksv keys p2p and ./ksv configure, and send the new state/my-peer.json to the coordinator"
import json, re, sys
e = list(json.load(open(sys.argv[1])).values())[0]["enode"]
host = re.search(r"@([0-9.]+):", e).group(1)
env = dict(l.strip().split("=", 1) for l in open(sys.argv[2]) if "=" in l and not l.startswith("#"))
sys.exit(0 if env.get("P2P_HOST") == host else 1)
PY
mkdir -p "$DATA"
if has_wallet && (( ! NOVC )); then
  [[ -f "$SECRETS/validators/node$N/mnemonic.txt" ]] && warn "the validator mnemonic is still on this server: back it up offline, then ./ksv keys remove-mnemonic"
  ok "validator wallet present: the validator client will start"
  echo "    ${Y}Run these validator keys on THIS node only. The same key running twice is slashed.${NC}"
  SERVICES=(el cl vc)
else
  (( NOVC )) && info "--no-validator: execution client and beacon node only"
  has_wallet || info "no validator wallet: running a full node (execution client + beacon node)"
  SERVICES=(el cl)
fi

step "Starting ${SERVICES[*]}"
dc up -d "${SERVICES[@]}" 2>&1 | sed 's/^/    /'
(( NOVC )) && running vc && { dc stop vc 2>&1 | sed 's/^/    /'; }
(( WAIT )) || exit 0

step "Waiting for health checks"
for s in "${SERVICES[@]}"; do
  for _ in $(seq 1 90); do
    h="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$(container "$s")" 2>/dev/null || echo missing)"
    [[ "$h" == healthy ]] && break
    sleep 2
  done
  [[ "$h" == healthy ]] && ok "$s healthy" || { warn "$s is $h after 3 minutes: ./ksv logs $s"; }
done
echo
"$KSV_ROOT/scripts/status.sh" --brief || true
