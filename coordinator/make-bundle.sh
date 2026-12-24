#!/usr/bin/env bash
# For the NETWORK COORDINATOR: publish the public files external validators need.
#
#   coordinator/make-bundle.sh --core DIR [--peers FILE] [--out FILE]
#
#   --core DIR    the Ksarovar core checkout that holds the network (configs/generated ...)
#   --peers FILE  peer table to publish instead of configs/generated/p2p.json, e.g. one with
#                 the servers' real addresses (or the Docker table deploy/docker/generated/p2p.json)
#   --out FILE    default ./downloads/ksarovar-network-<genesis>.tar.gz
#
# Uses the core's own scripts/package.sh network (public files only), then adds
# SHA256SUMS and NETWORK.txt (network ID, genesis hash, fork version, genesis time) and
# refuses to finish if anything secret-looking is inside. Publish the bundle's SHA-256
# and the genesis hash through a channel operators trust (website, signed announcement).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
CORE=""; PEERS=""; OUT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --core) CORE="$(cd "$2" && pwd)"; shift 2 ;;
    --peers) PEERS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    *) sed -n '2,15p' "$0"; exit 1 ;;
  esac
done
[[ -x "$CORE/scripts/package.sh" ]] || { echo "--core must be a Ksarovar core checkout (scripts/package.sh)" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

echo "==> Core: scripts/package.sh network"
pkg_out="$("$CORE/scripts/package.sh" network)"
pkg="$(echo "$pkg_out" | sed -n 1p | awk '{print $1}')"
[[ -f "$CORE/$pkg" ]] || { echo "package.sh did not produce a tarball" >&2; exit 1; }
mkdir -p "$HERE/.build"; STAGE="$(mktemp -d "$HERE/.build/bundle-XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
tar -xzf "$CORE/$pkg" -C "$STAGE"; rm -f "$CORE/$pkg"
rmdir "$CORE/dist" 2>/dev/null || true
find "$STAGE" \( -name .DS_Store -o -name '._*' \) -delete   # OS metadata, not network files
if [[ -n "$PEERS" ]]; then
  cp "$PEERS" "$STAGE/configs/generated/p2p.json"; echo "    peer table: $PEERS"
fi

echo "==> Secret scan"
bad="$(cd "$STAGE" && find . -type f \( -name '*nodekey*' -o -name '*p2p-key*' -o -name '*.hex' -o -name 'mnemonic*' \
        -o -name '*password*' -o -name '*private*' -o -name '*keystore*' -o -name 'server.env' \) | head)"
[[ -z "$bad" ]] || { echo "REFUSED: secret-looking files in the bundle: $bad" >&2; exit 1; }
if grep -rIlE 'PQ_SEED|PRIVATE KEY|"crypto"[[:space:]]*:' "$STAGE" >/dev/null 2>&1; then
  echo "REFUSED: key material found in: $(grep -rIlE 'PQ_SEED|PRIVATE KEY|"crypto"[[:space:]]*:' "$STAGE" | head -3)" >&2; exit 1
fi
echo "    ok  no keys, passwords, mnemonics or server settings"

G="$STAGE/configs/generated"
gh="$(sed -n 's/^EL_GENESIS_HASH=//p' "$G/genesis-info.env")"
{
  echo "# Ksarovar network bundle (public). Verify GENESIS_HASH against the network's announcement."
  echo "NETWORK_NAME=$(sed -n 's/^NETWORK_NAME=\([^ #]*\).*/\1/p' "$STAGE/configs/network/values.env")"
  echo "CHAIN_ID=$(sed -n 's/^CHAIN_ID=//p' "$G/genesis-info.env")"
  echo "GENESIS_HASH=$gh"
  echo "GENESIS_VALIDATORS_ROOT=$(sed -n 's/^GENESIS_VALIDATORS_ROOT=//p' "$G/genesis-info.env")"
  echo "GENESIS_TIME=$(sed -n 's/^GENESIS_TIME=//p' "$G/genesis-info.env")"
  echo "GENESIS_FORK_VERSION=$(sed -n "s/^GENESIS_FORK_VERSION: *//p" "$G/cl/config.yaml")"
  echo "PEERS=$(python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1])), key=lambda s:int(s[4:]))))' "$G/p2p.json")"
  echo "CREATED=$(date -u +%FT%TZ)"
} > "$STAGE/NETWORK.txt"
(cd "$STAGE" && find configs NETWORK.txt -type f | LC_ALL=C sort | while read -r f; do sha "$f"; done | sed 's/  \*\{0,1\}/ /' > SHA256SUMS)

[[ -n "$OUT" ]] || { mkdir -p "$HERE/downloads"; OUT="$HERE/downloads/ksarovar-network-${gh:2:8}.tar.gz"; }
export COPYFILE_DISABLE=1
tar -czf "$OUT" -C "$STAGE" SHA256SUMS NETWORK.txt configs
echo "==> $OUT"
sed 's/^/    /' "$STAGE/NETWORK.txt" | grep -v '^    #'
echo "    BUNDLE_SHA256=$(sha "$OUT" | awk '{print $1}')"
echo "Publish GENESIS_HASH and BUNDLE_SHA256 with the bundle. Operators set them in .env"
echo "(KSR_GENESIS_HASH, KSR_NETWORK_BUNDLE_SHA256)."
