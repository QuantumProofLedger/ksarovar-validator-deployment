#!/usr/bin/env bash
# ./ksv keys <command>
#
#   init                 p2p + jwt (what every node needs; never overwrites)
#   p2p                  node identity: secp256k1 + ML-DSA-44 keys for both layers (official
#                        ksr-p2pkeys). Writes state/my-peer.json: your PUBLIC peer entry, the
#                        only thing the coordinator needs. Run again after changing P2P_HOST:
#                        the keys are kept, only the address changes.
#   jwt                  Engine API secret shared by this node's execution client and beacon node
#   operator             a new ML-DSA-44 account (encrypted keystore) for deposits, fees and
#                        withdrawals (official ksr-wallet). Better: use an account you already
#                        control offline and only set its address in .env.
#   validator COUNT      COUNT new validator keys + deposit data (official validator-keys.sh):
#                        mnemonic, Prysm wallet + password, state/validators/deposits/nodeN.json
#   add SET COUNT        another set of validator keys for THIS node (e.g. batch2): own mnemonic,
#                        deposit data state/validators/deposits/SET.json. Then: ./ksv register --set SET
#                        and ./ksv keys import SET
#   import SET           import set SET into this node's validator wallet (stops and restarts the
#                        validator client; refused if SET was imported before)
#   list                 public overview: identity, accounts, validator public keys
#   remove-mnemonic [SET]      delete the mnemonic from this machine after you have backed it up OFFLINE
#
# All keys are created locally, by the official tools in the kit image, with no network
# (docker --network none), as files owned by you with mode 0600 in KSR_SECRETS_DIR (0700).
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_kit
N="$KSR_NODE"
cmd="${1:-help}"; shift || true

ensure_secrets() { secure_dir "$SECRETS"; }

keys_p2p() {
  ensure_secrets
  is_ipv4 "${P2P_HOST:-}" || die "set P2P_HOST in .env first (the IPv4 address other nodes reach you at)"
  [[ -f "$NETDIR/values.env" ]] || die "run ./ksv configure first (the network's port settings are needed)"
  local existed=0; [[ -f "$SECRETS/p2p/node$N/el-nodekey-pq" ]] && existed=1
  step "Node identity node$N (host $P2P_HOST)"
  mkdir -p "$STATE"; rm -f "$STATE/.p2p-new.json"
  tool --net none -v "$STATE:/state" -- "set -e; umask 077
    ksr-p2pkeys -env /profile/values.env -secrets /profile/secrets -out /state/.p2p-new.json \
      -node node$N -index 1 -host $P2P_HOST >/dev/null"
  python3 -I - "$STATE/.p2p-new.json" "node$N" "$STATE/my-peer.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); e = t[sys.argv[2]]
json.dump({sys.argv[2]: e}, open(sys.argv[3], "w"), indent=2)
print("    enode           " + e["enode"][:40] + ".." + e["enode"][-75:])
print("    beacon (QUIC)   " + e["cl_multiaddr_pq"])
PY
  rm -f "$STATE/.p2p-new.json"; chmod 644 "$STATE/my-peer.json"
  chmod 700 "$SECRETS/p2p" "$SECRETS/p2p/node$N"; chmod 600 "$SECRETS/p2p/node$N"/*
  if (( existed )); then ok "existing keys kept (secrets/p2p/node$N), address updated"; else ok "new keys in secrets/p2p/node$N (0600)"; fi
  ok "public entry: state/my-peer.json  -> send it to the coordinator (docs/ONBOARDING.md step 6)"
}

keys_jwt() {
  ensure_secrets
  local f="$SECRETS/jwt/node$N.hex"
  if [[ -f "$f" ]]; then ok "Engine API secret exists (secrets/jwt/node$N.hex)"; return; fi
  mkdir -p "$SECRETS/jwt"; chmod 700 "$SECRETS/jwt"
  tool --net none -- "umask 077; openssl rand -hex 32 > /profile/secrets/jwt/node$N.hex"
  chmod 600 "$f"; ok "Engine API secret created (secrets/jwt/node$N.hex)"
}

keys_operator() {
  ensure_secrets
  local d="$SECRETS/operator"
  if [[ -f "$d/keystore.json" ]]; then
    step "Operator account exists"
  else
    step "New operator account (ML-DSA-44)"
    mkdir -p "$d"; chmod 700 "$d"
    tool --net none -- "set -e; umask 077
      openssl rand -hex 32 > /profile/secrets/operator/password.txt
      ksr-wallet new --keystore /profile/secrets/operator/keystore.json --password-file /profile/secrets/operator/password.txt >/dev/null"
    chmod 600 "$d"/*
  fi
  local a; a="$(operator_address)"
  ok "address $a"
  info "keystore secrets/operator/keystore.json, password secrets/operator/password.txt"
  info "back both up offline. Use this address in .env as FEE_RECIPIENT and/or KSR_WITHDRAWAL_ADDRESS,"
  info "fund it with 32 KSR per validator + fees, then: ./ksv configure"
}
operator_address() {
  tool --net none -- "ksr-wallet address --keystore /profile/secrets/operator/keystore.json --password-file /profile/secrets/operator/password.txt" | tail -1
}

keys_validator() {
  local count="${1:-}"
  [[ "$count" =~ ^[1-9][0-9]*$ ]] || die "usage: ./ksv keys validator COUNT   (each validator needs a 32 KSR deposit)"
  [[ -d "$SECRETS/validators/node$N" ]] && die "secrets/validators/node$N already exists: keys are never overwritten.
  To add more validators to this node later see docs/OPERATIONS.md (Adding validators)."
  local w="${KSR_WITHDRAWAL_ADDRESS:-}"
  if [[ -z "$w" ]]; then
    [[ -f "$SECRETS/operator/keystore.json" ]] || die "set KSR_WITHDRAWAL_ADDRESS in .env (an address you control), or create one: ./ksv keys operator"
    w="$(operator_address)"; info "withdrawal address: the operator account $w"
  fi
  is_addr "$w" || die "withdrawal address $w is invalid"
  echo
  echo "  The withdrawal address receives rewards and, after an exit, the stake."
  echo "  It is written into the deposit and can NOT be changed later:  $w"
  confirm "Create $count validator key(s) with this withdrawal address?" || die "cancelled"
  ensure_secrets; mkdir -p "$SECRETS/validators" "$STATE/validators/deposits"; chmod 700 "$SECRETS/validators"
  step "Validator keys (official scripts/validator-keys.sh, no network)"
  tool --net none -- "/opt/ksarovar/scripts/validator-keys.sh node$N $count $w" | sed -n '/^==>/p;/validator ID/p' | sed 's/^/    /'
  [[ -f "$STATE/validators/deposits/node$N.json" ]] || die "validator-keys.sh did not write the deposit data"
  find "$SECRETS/validators/node$N" -type d -exec chmod 700 {} + ; find "$SECRETS/validators/node$N" -type f -exec chmod 600 {} +
  ok "wallet secrets/validators/node$N/assigned/prysm (+ wallet-password.txt)"
  ok "deposit data state/validators/deposits/node$N.json (public)"
  echo
  echo "  ${B}Back up the mnemonic OFFLINE now${NC} (paper or encrypted USB):"
  echo "      $SECRETS/validators/node$N/mnemonic.txt"
  echo "  It is the only way to recover these keys. Then remove it from this server:"
  echo "      ./ksv keys remove-mnemonic"
  echo "  Next: ./ksv register   (sends the deposits, once your node is synced)"
}

withdrawal_address() {
  local w="${KSR_WITHDRAWAL_ADDRESS:-}"
  if [[ -z "$w" ]]; then
    [[ -f "$SECRETS/operator/keystore.json" ]] || die "set KSR_WITHDRAWAL_ADDRESS in .env (an address you control), or create one: ./ksv keys operator"
    w="$(operator_address)"
  fi
  is_addr "$w" || die "withdrawal address $w is invalid"
  echo "$w"
}

keys_add() {
  local set="${1:-}" count="${2:-}"
  [[ "$set" =~ ^[A-Za-z0-9_-]+$ && "$count" =~ ^[1-9][0-9]*$ ]] || die "usage: ./ksv keys add SET COUNT   (SET: letters, digits, - and _)"
  [[ "$set" =~ ^node[0-9]+$ ]] && die "set names nodeN are reserved for a node's own wallet: choose e.g. batch2"
  [[ -d "$SECRETS/validators/$set" ]] && die "set $set already exists: keys are never overwritten"
  has_wallet || die "this node has no validator wallet yet: start with ./ksv keys validator COUNT"
  local w; w="$(withdrawal_address)"
  echo "  Withdrawal address for set $set (can NOT be changed later): $w"
  confirm "Create $count validator key(s) in set $set?" || die "cancelled"
  step "Validator keys, set $set (official scripts/validator-keys.sh, no network)"
  tool --net none -- "/opt/ksarovar/scripts/validator-keys.sh $set $count $w" | sed -n '/validator ID/p' | sed 's/^/    /'
  [[ -f "$STATE/validators/deposits/$set.json" ]] || die "validator-keys.sh did not write the deposit data"
  find "$SECRETS/validators/$set" -type d -exec chmod 700 {} + ; find "$SECRETS/validators/$set" -type f -exec chmod 600 {} +
  ok "set $set: secrets/validators/$set, deposit data state/validators/deposits/$set.json"
  echo "  Back up secrets/validators/$set/mnemonic.txt OFFLINE (it is a separate mnemonic)."
  echo "  Next: ./ksv register --set $set, then ./ksv keys import $set"
}

keys_import() {
  local set="${1:-}"
  [[ -n "$set" && -d "$SECRETS/validators/$set/assigned/keys" ]] || die "usage: ./ksv keys import SET (no keystores in secrets/validators/$set/assigned/keys)"
  [[ "$set" != "node$N" ]] || die "set node$N is this node's wallet already"
  has_wallet || die "this node has no validator wallet"
  local mark="$SECRETS/validators/$set/IMPORTED_INTO"
  [[ -f "$mark" ]] && die "set $set was already imported into $(cat "$mark"). Refused: one key, one validator client."
  confirm "Import set $set into node $N's wallet? It must not run anywhere else." || die "cancelled"
  local was=0; running vc && { was=1; step "Stopping the validator client"; dc stop vc 2>&1 | sed 's/^/    /'; }
  step "Importing set $set (official ksarovar-validator accounts import)"
  # The same import scripts/import-validators.sh performs on native nodes.
  # SET and N are validated above (letters, digits, - and _), so they are safe inside the script.
  local script
  script='set -e
    W=/profile/secrets/validators/node@N@/assigned/prysm
    P=/profile/secrets/validators/node@N@/wallet-password.txt
    for k in /profile/secrets/validators/@SET@/assigned/keys/0x*; do
      id=$(basename "$k")
      ksarovar-validator accounts import --accept-terms-of-use --wallet-dir "$W" --wallet-password-file "$P" \
        --keys-dir "$k/voting-keystore.json" \
        --account-password-file "/profile/secrets/validators/@SET@/assigned/secrets/$id" >/tmp/imp.log 2>&1 \
        || { tail -3 /tmp/imp.log; exit 1; }
      echo "    imported ${id:0:18}.."
    done
    echo "    wallet now holds $(ksarovar-validator accounts list --accept-terms-of-use --wallet-dir "$W" \
        --wallet-password-file "$P" 2>/dev/null | grep -ci "validating public key") key(s)"'
  script="${script//@N@/$N}"; script="${script//@SET@/$set}"
  tool --net none -- "$script" \
    || { (( was )) && dc up -d vc >/dev/null 2>&1; die "import failed (validator client restarted with the old wallet)"; }
  echo "node$N $(date -u +%FT%TZ)" > "$mark"; chmod 600 "$mark"
  find "$SECRETS/validators/node$N" -type f -exec chmod 600 {} +
  ok "set $set imported into node $N"
  if (( was )); then dc up -d vc 2>&1 | sed 's/^/    /'; fi
}

keys_list() {
  step "Node $N"
  if [[ -f "$STATE/my-peer.json" ]]; then
    python3 -c 'import json,sys; [print("    identity  "+v["enode"][:30]+"...?pqid="+v["enode"].split("pqid=")[1][:16]+"..\n    beacon    "+v["cl_multiaddr_pq"]) for v in json.load(open(sys.argv[1])).values()]' "$STATE/my-peer.json"
  else
    info "no node identity (./ksv keys p2p)"
  fi
  [[ -f "$SECRETS/jwt/node$N.hex" ]] && info "Engine API secret present" || info "no Engine API secret (./ksv keys jwt)"
  [[ -f "$SECRETS/operator/keystore.json" ]] && info "operator account $(operator_address)"
  local f set where any=0
  for f in "$STATE"/validators/deposits/*.json; do
    [[ -f "$f" ]] || continue
    set="$(basename "$f" .json)"
    if [[ "$set" == "node$N" ]]; then where="this node's wallet"
    elif [[ -f "$SECRETS/validators/$set/IMPORTED_INTO" ]]; then where="imported into $(cut -d' ' -f1 "$SECRETS/validators/$set/IMPORTED_INTO")"
    else where="not imported (./ksv keys import $set)"; fi
    any=1
    python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
print("    set %s: %d validator(s), %s, withdrawal credentials %s" % (sys.argv[2], len(d), sys.argv[3], d[0]["withdrawal_credentials"]))
for x in d:
    k=x["pubkey"].removeprefix("0x")
    print("      0x%s.. (%d-byte key, %s gwei)" % (k[:24], len(k)//2, x["amount"]))' "$f" "$set" "$where"
  done
  (( any )) || info "no validator keys (./ksv keys validator COUNT)"
  for m in "$SECRETS"/validators/*/mnemonic.txt; do
    [[ -f "$m" ]] && warn "mnemonic of set $(basename "$(dirname "$m")") is still on this machine (back it up, then ./ksv keys remove-mnemonic)"
  done
  return 0
}

keys_remove_mnemonic() {
  # All sets, or the one named. Mnemonics are never needed on the server.
  local only="${1:-}" files=() m
  for m in "$SECRETS"/validators/*/mnemonic.txt; do
    [[ -f "$m" ]] || continue
    [[ -z "$only" || "$(basename "$(dirname "$m")")" == "$only" ]] && files+=("$m")
  done
  [[ ${#files[@]} -gt 0 ]] || { ok "no mnemonic on this machine${only:+ for set $only}"; return; }
  echo "  Mnemonics on this machine:"
  for m in "${files[@]}"; do echo "      ${m#$KSV_ROOT/}"; done
  echo "  Without an offline copy, a lost server means lost validator keys."
  local a; read -r -p "  Type 'backed up' to confirm they are stored offline: " a
  [[ "$a" == "backed up" ]] || die "nothing deleted"
  # Overwrite before deleting (best effort; SSDs and copy-on-write filesystems may keep copies:
  # better still, generate the keys on an offline machine, docs/SECURITY.md).
  local size
  for m in "${files[@]}"; do
    size=$(wc -c < "$m"); head -c "$size" /dev/urandom > "$m"; rm -f "$m"
    ok "deleted ${m#$KSV_ROOT/}"
  done
}

case "$cmd" in
  init) keys_p2p; keys_jwt ;;
  p2p) keys_p2p ;;
  jwt) keys_jwt ;;
  operator) keys_operator ;;
  validator) keys_validator "$@" ;;
  add) keys_add "$@" ;;
  import) keys_import "$@" ;;
  list) keys_list ;;
  remove-mnemonic) keys_remove_mnemonic "$@" ;;
  *) sed -n '2,25p' "$0"; [[ "$cmd" == help ]] || exit 1 ;;
esac
