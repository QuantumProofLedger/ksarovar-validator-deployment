#!/usr/bin/env bash
# ./ksv configure [--force-new-genesis]
#
# Imports the network bundle (KSR_NETWORK_BUNDLE), verifies it, builds this node's peer
# table and writes the runtime settings. Safe to run again after every .env change.
#
# Verification (nothing is installed if one fails):
#   * bundle SHA-256 (KSR_NETWORK_BUNDLE_SHA256) and the bundle's own SHA256SUMS, if present
#   * network ID: values.env CHAIN_ID, genesis.json chainId and config.yaml DEPOSIT_CHAIN_ID
#     all equal KSR_CHAIN_ID
#   * the official ksr-check: execution genesis, consensus config and consensus genesis
#     state describe the same network
#   * the genesis block hash, computed by the official execution client from genesis.json,
#     equals KSR_GENESIS_HASH (the value the network announced)
#   * an already imported genesis is never replaced by a different one (a different chain)
#
# Writes: network/ (values.env, generated/), state/p2p.json, state/validators/accounts.json,
#         state/runtime.env, state/my-peer.json is left alone (./ksv keys p2p writes it).
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_kit
FORCE=0; [[ "${1:-}" == --force-new-genesis ]] && FORCE=1

# ---------------------------------------------------------------------------- settings
step "Settings (.env)"
[[ "${KSR_CHAIN_ID:-}" =~ ^[0-9]+$ ]] || die "KSR_CHAIN_ID must be the network ID (a number)"
[[ "${KSR_GENESIS_HASH:-}" =~ ^0x[0-9a-fA-F]{64}$ ]] || die "KSR_GENESIS_HASH must be the network's genesis hash (0x + 64 hex), as published by the network"
is_ipv4 "${P2P_HOST:-}" || die "P2P_HOST must be the IPv4 address other nodes reach this server at"
is_ipv4 "${BIND_ADDRESS:-0.0.0.0}" || die "BIND_ADDRESS must be an IPv4 address (0.0.0.0 = all interfaces)"
is_ipv4 "${KSR_RPC_ADDRESS:-127.0.0.1}" || die "KSR_RPC_ADDRESS must be an IPv4 address"
case "$KSR_NETWORK_MODE" in
  host) ;;
  bridge) is_ipv4 "${KSR_BRIDGE_IP:-}" || die "bridge mode needs KSR_BRIDGE_IP (this node's address on $KSR_BRIDGE_NETWORK)"
          docker network inspect "${KSR_BRIDGE_NETWORK:-ksarovar-p2p}" >/dev/null 2>&1 || die "Docker network ${KSR_BRIDGE_NETWORK:-ksarovar-p2p} does not exist" ;;
  *) die "KSR_NETWORK_MODE must be host or bridge" ;;
esac
# The beacon node needs it too (--suggested-fee-recipient), so even a full node sets it.
is_addr "${FEE_RECIPIENT:-}" || die "FEE_RECIPIENT must be your address (0x + 40 hex): it receives the fees of blocks your
  validators propose, and the beacon node needs it even without validators. No address yet? ./ksv keys operator"
[[ -z "${KSR_WITHDRAWAL_ADDRESS:-}" ]] || is_addr "$KSR_WITHDRAWAL_ADDRESS" || die "KSR_WITHDRAWAL_ADDRESS must be 0x + 40 hex characters"
ok "node $KSR_NODE, network ID $KSR_CHAIN_ID, P2P_HOST $P2P_HOST, mode $KSR_NETWORK_MODE"

# ---------------------------------------------------------------------------- bundle
step "Network bundle"
BUNDLE="$(abspath "${KSR_NETWORK_BUNDLE:?set KSR_NETWORK_BUNDLE in .env}")"
# What the running node uses; compared at the end to say whether a restart is needed.
fingerprint() { { cat "$NETDIR/values.env" "$NETDIR"/generated/*/* "$NETDIR"/generated/*.* "$STATE/p2p.json" \
                  "$STATE/validators/accounts.json"; grep -v '^#' "$STATE/runtime.env"; } 2>/dev/null | cksum || true; }   # files may not exist yet
FP_BEFORE="$(fingerprint)"
STAGE="$KSV_ROOT/.build/bundle"; rm -rf "$STAGE"; mkdir -p "$STAGE"
sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
if [[ -f "$BUNDLE" ]]; then
  if [[ -n "${KSR_NETWORK_BUNDLE_SHA256:-}" ]]; then
    [[ "$(sha256_of "$BUNDLE")" == "${KSR_NETWORK_BUNDLE_SHA256#sha256:}" ]] || die "bundle SHA-256 mismatch: $(sha256_of "$BUNDLE")"
    ok "bundle SHA-256 verified"
  else
    warn "no KSR_NETWORK_BUNDLE_SHA256: the bundle is verified by its genesis hash only"
  fi
  # Refuse absolute paths and .. in the archive before unpacking it.
  if tar -tzf "$BUNDLE" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then die "bundle contains unsafe paths"; fi
  tar -xzf "$BUNDLE" -C "$STAGE" --no-same-owner
elif [[ -d "$BUNDLE" ]]; then
  cp -R "$BUNDLE/." "$STAGE/"
else
  die "KSR_NETWORK_BUNDLE $BUNDLE not found"
fi
# Layout of scripts/package.sh network (configs/...) or the same folders at the top.
BROOT="$STAGE"; [[ -d "$STAGE/configs" ]] && BROOT="$STAGE/configs"
VALUES="$BROOT/network/values.env"; [[ -f "$VALUES" ]] || VALUES="$BROOT/values.env"
GENDIR="$BROOT/generated"
for f in "$VALUES" "$GENDIR/el/genesis.json" "$GENDIR/cl/config.yaml" "$GENDIR/cl/genesis.ssz" "$GENDIR/cl/genesis.json" "$GENDIR/p2p.json"; do
  [[ -f "$f" ]] || die "bundle is missing ${f#"$STAGE"/} (expected the layout of the core's scripts/package.sh network)"
done
DEPOSITS="$BROOT/validators/deposit_data.json"
if [[ -f "$STAGE/SHA256SUMS" ]]; then
  (cd "$STAGE" && while read -r sum file; do
     [[ "$(sha256_of "$file")" == "$sum" ]] || { echo "SHA256SUMS mismatch: $file" >&2; exit 1; }
   done < SHA256SUMS) || die "bundle content does not match its SHA256SUMS"
  ok "bundle SHA256SUMS: $(wc -l < "$STAGE/SHA256SUMS" | tr -d ' ') files verified"
fi

# ---------------------------------------------------------------------------- network ID
step "Network ID"
cid_values="$(sed -n 's/^CHAIN_ID=\([0-9]*\).*/\1/p' "$VALUES" | head -1)"
cid_genesis="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["config"]["chainId"])' "$GENDIR/el/genesis.json")"
cid_cl="$(sed -n "s/^DEPOSIT_CHAIN_ID: *\([0-9]*\).*/\1/p" "$GENDIR/cl/config.yaml" | head -1)"
for v in "values.env:$cid_values" "genesis.json:$cid_genesis" "config.yaml:$cid_cl"; do
  [[ "${v#*:}" == "$KSR_CHAIN_ID" ]] || die "network ID mismatch: ${v%%:*} says ${v#*:}, KSR_CHAIN_ID is $KSR_CHAIN_ID. Wrong bundle or wrong .env."
done
ok "network ID $KSR_CHAIN_ID in values.env, genesis.json and config.yaml"

# ---------------------------------------------------------------------------- genesis
step "Genesis (official tools)"
CHECK_DEPOSITS=()
[[ -f "$DEPOSITS" ]] && CHECK_DEPOSITS=(-v "$DEPOSITS:/b/deposit_data.json:ro")
out="$(docker run --rm --network none --user "$(id -u):$(id -g)" --read-only --cap-drop ALL \
  --security-opt no-new-privileges:true --tmpfs /x:rw,exec,size=2g -e HOME=/x \
  -v "$VALUES:/b/values.env:ro" -v "$GENDIR:/b/generated:ro" ${CHECK_DEPOSITS[@]+"${CHECK_DEPOSITS[@]}"} \
  --entrypoint bash "$KIT_IMAGE" -c '
    set -e
    if [ -f /b/deposit_data.json ]; then
      ksr-check -env /b/values.env -el-genesis /b/generated/el/genesis.json -cl-config /b/generated/cl/config.yaml \
        -cl-genesis /b/generated/cl/genesis.json -deposits /b/deposit_data.json >/x/check.log 2>&1 \
        || { cat /x/check.log; echo "KSR_CHECK_FAILED"; exit 1; }
      echo "CHECKS $(tail -1 /x/check.log)"
    else
      echo "CHECKS skipped (bundle has no validators/deposit_data.json)"
    fi
    ksarovar --datadir /x/el --state.scheme path init /b/generated/el/genesis.json >/x/init.log 2>&1 || { cat /x/init.log; exit 1; }
    echo "HASH $(ksarovar --datadir /x/el --state.scheme path --nodiscover --maxpeers 0 --ipcdisable --port 0 \
         --authrpc.port 0 --verbosity 0 --exec "eth.getBlockByNumber(0).hash" console 2>/dev/null | tr -d "\"" | tail -1)"')" \
  || die "genesis verification failed:
$out"
echo "$out" | grep '^CHECKS' | sed 's/^CHECKS /    ksr-check: /'
hash="$(echo "$out" | sed -n 's/^HASH //p')"
lc() { echo "$1" | tr "[:upper:]" "[:lower:]"; }
[[ "$(lc "$hash")" == "$(lc "$KSR_GENESIS_HASH")" ]] || die "genesis hash mismatch: the bundle's genesis.json gives $hash, the network announced $KSR_GENESIS_HASH. Do not use this bundle."
ok "genesis hash $hash (computed by ksarovar from genesis.json)"
info_hash="$(sed -n 's/^EL_GENESIS_HASH=//p' "$GENDIR/genesis-info.env" 2>/dev/null || true)"
[[ -z "$info_hash" || "$(lc "$info_hash")" == "$(lc "$hash")" ]] || die "genesis-info.env says $info_hash, genesis.json gives $hash"

if [[ -f "$NETDIR/generated/el/genesis.json" ]] && ! cmp -s "$NETDIR/generated/el/genesis.json" "$GENDIR/el/genesis.json"; then
  (( FORCE )) || die "a DIFFERENT genesis is already imported in network/. That is another chain: its chain data in $DATA would be invalid.
  Only if you really change networks: ./ksv stop, move $DATA away, then ./ksv configure --force-new-genesis"
  warn "replacing the imported genesis (--force-new-genesis)"
fi

# ---------------------------------------------------------------------------- install
rm -rf "$NETDIR.new"; mkdir -p "$NETDIR.new/generated/el" "$NETDIR.new/generated/cl"
cp "$VALUES" "$NETDIR.new/values.env"
cp "$GENDIR/el/genesis.json" "$NETDIR.new/generated/el/"
cp "$GENDIR/cl/config.yaml" "$GENDIR/cl/genesis.ssz" "$GENDIR/cl/genesis.json" "$NETDIR.new/generated/cl/"
for f in genesis-info.env p2p.json; do [[ -f "$GENDIR/$f" ]] && cp "$GENDIR/$f" "$NETDIR.new/generated/"; done
[[ -f "$GENDIR/cl/deposit_contract_block.txt" ]] && cp "$GENDIR/cl/deposit_contract_block.txt" "$NETDIR.new/generated/cl/"
echo "KSV_IMPORTED_FROM=$(basename "$BUNDLE")
KSV_IMPORTED_AT=$(date -u +%FT%TZ)
KSV_GENESIS_HASH=$hash" > "$NETDIR.new/IMPORTED"
chmod -R a+rX,go-w "$NETDIR.new"
# Update network/ IN PLACE: a running node bind-mounts network/values.env and network/generated, and
# replacing the folder or a file (new inode) would leave its containers with deleted files.
python3 -I - "$NETDIR.new" "$NETDIR" <<'PY'
import os, sys
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
want = set()
for root, dirs, files in os.walk(src):
    rel = os.path.relpath(root, src)
    os.makedirs(os.path.join(dst, rel), exist_ok=True)
    for f in files:
        r = os.path.normpath(os.path.join(rel, f)); want.add(r)
        a, b = os.path.join(src, r), os.path.join(dst, r)
        data = open(a, "rb").read()
        if not os.path.exists(b) or open(b, "rb").read() != data:
            with open(b, "r+b" if os.path.exists(b) else "wb") as fh:   # same inode when it exists
                fh.seek(0); fh.write(data); fh.truncate()
        os.chmod(b, os.stat(a).st_mode & 0o777)
for root, dirs, files in os.walk(dst):
    for f in files:
        r = os.path.normpath(os.path.relpath(os.path.join(root, f), dst))
        if r not in want: os.remove(os.path.join(root, f))
PY
rm -rf "$NETDIR.new" "$STAGE"
ok "network files installed in network/"

# ---------------------------------------------------------------------------- peer table
step "Peer table (bootstrap nodes and peers)"
BASE="$NETDIR/generated/p2p.json"
[[ -n "${KSR_PEERS_FILE:-}" ]] && BASE="$(abspath "$KSR_PEERS_FILE")"
EXTRA=""; [[ -n "${KSR_EXTRA_PEERS_FILE:-}" ]] && EXTRA="$(abspath "$KSR_EXTRA_PEERS_FILE")"
mkdir -p "$STATE"
python3 -I - "$BASE" "$EXTRA" "node$KSR_NODE" "${KSR_PEER_ALLOWLIST:-}" "$STATE/my-peer.json" "$STATE/p2p.json" "${KSR_NETRESTRICT_EXTRA:-}" "$STATE/netrestrict" <<'PY' || exit 1
import json, os, re, sys
base, extra, me, allow, mine, out, nr_extra, nr_out = sys.argv[1:9]
def load(p):
    try:
        return json.load(open(p))
    except Exception as e:
        sys.exit(f"ERROR: peer table {p}: {e}")
table = load(base)
if extra:
    for k, v in load(extra).items():
        if not k.startswith("_"):
            table[k] = v
if allow.split():
    keep = set(allow.split()) | {me}
    table = {k: v for k, v in table.items() if k in keep}
    missing = set(allow.split()) - set(table)
    if missing:
        sys.exit(f"ERROR: KSR_PEER_ALLOWLIST names {', '.join(sorted(missing))}, which the peer table does not have")
own = load(mine) if os.path.exists(mine) else None
ips = []
for name, p in sorted(table.items()):
    if not re.fullmatch(r"node[0-9]+", name):
        sys.exit(f"ERROR: peer table entry '{name}': names must be nodeN")
    enode, cl = p.get("enode", ""), p.get("cl_multiaddr_pq", "")
    m = re.fullmatch(r"enode://([0-9a-f]{128})@([0-9.]+):([0-9]+)\?pqid=([0-9a-f]{64})", enode)
    if not m:
        sys.exit(f"ERROR: {name}: enode must be enode://<id>@<ipv4>:<port>?pqid=<post-quantum id>, got {enode[:60]}..")
    if not re.fullmatch(r"/ip4/[0-9.]+/udp/[0-9]+/quic-v1/p2p/[A-Za-z0-9]+", cl):
        sys.exit(f"ERROR: {name}: cl_multiaddr_pq must be a QUIC multiaddr with the post-quantum peer ID")
    if name == me:
        if own and (own.get("enode") != enode or own.get("cl_multiaddr_pq") != cl):
            sys.exit(f"ERROR: the peer table's {me} is not this node's identity (state/my-peer.json). "
                     "Another operator has this node number, or your keys changed: ask the coordinator.")
        continue
    ips.append(m.group(2))
peers = [k for k in table if k != me]
if not peers:
    sys.exit("ERROR: the peer table has no other node to connect to")
json.dump(table, open(out, "w"), indent=2); os.chmod(out, 0o644)
cidrs = sorted({ip + "/32" for ip in ips}) + [c for c in nr_extra.replace(",", " ").split() if c]
open(nr_out, "w").write(",".join(cidrs))
print(f"    ok  {len(peers)} peer(s): {' '.join(sorted(peers, key=lambda s: int(s[4:])))}" + (f" (+ own entry {me})" if me in table else ""))
PY
NETRESTRICT="$(cat "$STATE/netrestrict")"; rm -f "$STATE/netrestrict"
ok "execution-layer peers limited to $NETRESTRICT"
[[ -f "$STATE/my-peer.json" ]] || info "no node identity yet: run ./ksv keys init"
python3 -c 'import json,sys; t=json.load(open(sys.argv[1])); sys.exit(0 if sys.argv[2] in t else 1)' "$STATE/p2p.json" "node$KSR_NODE" \
  || info "node$KSR_NODE is not in this bundle's peer table: the network's nodes dial you once the coordinator has added state/my-peer.json to theirs (docs/ONBOARDING.md step 6); a later bundle will list you"

# ---------------------------------------------------------------------------- runtime
step "Runtime settings"
mkdir -p "$STATE/validators"
if [[ -n "${FEE_RECIPIENT:-}" ]]; then
  printf '{\n  "node%s": "%s"\n}\n' "$KSR_NODE" "$FEE_RECIPIENT" > "$STATE/validators/accounts.json"
else
  echo '{}' > "$STATE/validators/accounts.json"
fi
chmod 644 "$STATE/validators/accounts.json"
CL_FLAGS="${KSR_EXTRA_CL_FLAGS:-}"
[[ -n "${KSR_CHECKPOINT_SYNC_URL:-}" ]] && CL_FLAGS="--checkpoint-sync-url=$KSR_CHECKPOINT_SYNC_URL $CL_FLAGS"
{
  echo "# Written by ./ksv configure on $(date -u +%FT%TZ). Do not edit: change .env and run configure."
  echo "KSR_NODE=$KSR_NODE"
  echo "PORT_OFFSET=0"
  echo "BIND_ADDRESS=${BIND_ADDRESS:-0.0.0.0}"
  echo "P2P_HOST=$P2P_HOST"
  echo "NETRESTRICT=$NETRESTRICT"
  echo "RPC_ADDRESS=${KSR_RPC_ADDRESS:-127.0.0.1}"
  echo "DEV_RPC_NODE="
  echo "P2P_IDENTITY=strict"
  echo "FEE_RECIPIENT=${FEE_RECIPIENT:-}"
  echo "EXTRA_EL_FLAGS=${KSR_EXTRA_EL_FLAGS:-}"
  echo "EXTRA_CL_FLAGS=${CL_FLAGS% }"
  echo "EXTRA_VC_FLAGS=${KSR_EXTRA_VC_FLAGS:-}"
} > "$STATE/runtime.env"
chmod 644 "$STATE/runtime.env"
ok "state/runtime.env"
FP_AFTER="$(fingerprint)"
if [[ "$FP_BEFORE" != "$FP_AFTER" ]] && running el; then
  warn "settings changed while the node is running: apply them with ./ksv restart"
fi
dc config --quiet || die "compose configuration is invalid"
ok "compose configuration valid"
echo
echo "Configured. Next: ./ksv keys init (first time), then ./ksv start"
