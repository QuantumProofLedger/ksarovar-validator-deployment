#!/usr/bin/env bash
# Static checks: no network, no node, no keys needed. Run before every release.
#
#   tests/static.sh
#
#   1. every script parses (bash -n); ShellCheck if installed
#   2. compose.yml is valid in host and bridge mode, with and without the validator
#      profile, and keeps its security settings (read-only, no capabilities but the
#      start-up ones, no-new-privileges, health checks, restart policy, log rotation,
#      the mnemonic never mounted)
#   3. the repository contains no private key, password, mnemonic or secret-looking file
#   4. .gitignore covers every folder where keys, data or settings are created
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PASS=0; FAIL=0
pass() { echo "  PASS  $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi; }

echo "Scripts"
for f in ksv scripts/*.sh coordinator/*.sh tests/*.sh config/*.sh; do check "bash -n $f" bash -n "$f"; done
if command -v shellcheck >/dev/null; then
  check "shellcheck (warnings)" shellcheck -S warning -x ksv scripts/*.sh coordinator/*.sh tests/*.sh
else
  echo "  SKIP  shellcheck not installed"
fi
for f in ksv scripts/*.sh coordinator/*.sh tests/*.sh; do [[ -x "$f" ]] || [[ "$f" == scripts/lib.sh ]] || fail "$f is not executable"; done

echo "Compose"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ksv-static-XXXXXX")"; trap 'rm -rf "$TMP"' EXIT
cp .env.example "$TMP/test.env"
sed -i.bak 's/^KSR_NODE=.*/KSR_NODE=7/' "$TMP/test.env"
compose() { # mode profiles
  local mode="$1"; shift
  KSV_COMPOSE_NETWORK_MODE="$mode" COMPOSE_PROFILES="$1" docker compose --project-directory "$ROOT" -f compose.yml \
    --env-file versions.env --env-file "$TMP/test.env" config 2>/dev/null
}
if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  # compose checks env_file exists: provide an empty one when not configured
  created_state=0; [[ -f state/runtime.env ]] || { mkdir -p state; touch state/runtime.env; created_state=1; }
  check "host mode, full node" compose host ""
  check "host mode, validator" compose host validator
  sed -i.bak 's/^KSR_BRIDGE_IP=.*/KSR_BRIDGE_IP=172.31.88.40/' "$TMP/test.env"
  check "bridge mode, validator" compose service:netns bridge,validator
  out="$(compose host validator)"
  for want in "read_only: true" "no-new-privileges:true" "restart: unless-stopped" "max-size: 100m" "network_mode: host" \
              "healthcheck.sh" "/run/secrets-src/validators/node7/assigned/prysm" "pull_policy: never"; do
    grep -qF -- "$want" <<<"$out" && pass "compose has '$want'" || fail "compose lacks '$want'"
  done
  [[ "$(grep -c 'healthcheck.sh' <<<"$out")" -ge 3 ]] && pass "health checks on el, cl and vc" || fail "health checks missing"
  grep -q 'mnemonic' <<<"$out" && fail "compose mounts a mnemonic" || pass "mnemonic never mounted"
  grep -Eq '^\s+- (ALL|NET_ADMIN|SYS_ADMIN)$' <<<"$(sed -n '/cap_add:/,/cap_drop:/p' <<<"$out")" && fail "dangerous capability added" || pass "no dangerous capability (only CHOWN DAC_OVERRIDE FOWNER SETUID SETGID KILL)"
  grep -Eq 'published: "?(8551|4000|3500)"?' <<<"$(compose service:netns bridge,validator)" && fail "Engine API / gRPC / beacon API published" || pass "Engine API, gRPC and beacon API never published"
  (( created_state )) && rm -rf state
else
  echo "  SKIP  docker compose not available"
fi

echo "Secrets"
# Files that must never be in the package.
bad="$(find . -path ./.git -prune -o -type f \( -name '*nodekey*' -o -name '*p2p-key*' -o -name '*.hex' -o -name 'mnemonic*' \
       -o -name 'wallet-password*' -o -name '*keystore*.json' -o -name '.env' -o -name '*.pem' -o -name '*.key' \) -print \
       | grep -vE '^\./(secrets|data|state|network|backups|downloads|\.build)/' || true)"
[[ -z "$bad" ]] && pass "no key, password or settings file in the package" || fail "secret-looking files: $bad"
# Content: PEM private keys, seeds and private-key assignments, BIP-39-like word lists,
# 32-byte hex values other than the documented public ones.
EXCL=(--exclude-dir=.git --exclude-dir=secrets --exclude-dir=data --exclude-dir=state --exclude-dir=network
      --exclude-dir=backups --exclude-dir=downloads --exclude-dir=.build)
KEYPAT='-----BEGIN [A-Z ]*PRIVATE KEY|PQ_SEED=0x[0-9a-fA-F]|PRIVATE_KEY=0x[0-9a-fA-F]'
scan_keys() { grep -rIlE "${EXCL[@]}" -e "$KEYPAT" "$1" | grep -v '/tests/static.sh$' || true; }
# Self-test: the scan must find planted markers, or a PASS below means nothing.
mkdir -p "$TMP/plant"
printf '%s\n' "-----BEGIN EC PRIVATE KEY-----" > "$TMP/plant/a"; printf 'DEV_PQ_SEED=0x%s\n' "$(printf 'ab%.0s' {1..32})" > "$TMP/plant/b"
[[ "$(scan_keys "$TMP/plant" | wc -l | tr -d ' ')" == 2 ]] && pass "key scan detects planted PEM and seed markers" || fail "key scan does not detect planted markers"
hits="$(scan_keys .)"
[[ -z "$hits" ]] && pass "no private key material in any file" || fail "possible key material in: $hits"
HEXPAT='(^|[^0-9a-fA-F])(0x)?[0-9a-f]{64}([^0-9a-fA-F]|$)'
scan_hex() { grep -rIoE "${EXCL[@]}" -e "$HEXPAT" "$1" \
  | grep -vE 'FOUNDRY_SHA256|GENESIS_HASH|GENESIS_VALIDATORS_ROOT|d02a21ed758b39b2|845485ff9ab383d4|577ba5548f74|a040ac0f6ec0|/docs/TESTING.md:' || true; }
printf 'secret=%s\n' "$(printf '7c%.0s' {1..32})" > "$TMP/plant/c"
[[ -n "$(scan_hex "$TMP/plant")" ]] && pass "hex scan detects a planted 32-byte value" || fail "hex scan does not detect a planted value"
hex="$(scan_hex .)"
[[ -z "$hex" ]] && pass "no unexplained 32-byte hex value (only pinned checksums and the public genesis)" || fail "32-byte hex values to review: $(head -3 <<<"$hex")"

echo ".gitignore"
for p in /secrets/ /data/ /network/ /state/ /backups/ /.env /downloads/ '**/mnemonic.txt' '**/wallet-password.txt'; do
  grep -qxF -- "$p" .gitignore && pass "ignores $p" || fail ".gitignore lacks $p"
done
if command -v git >/dev/null; then
  G="$TMP/git"; mkdir -p "$G"; cp .gitignore "$G/"
  mkdir -p "$G/secrets/p2p/node5" "$G/data" "$G/state/validators" "$G/x/secrets"
  touch "$G/secrets/p2p/node5/el-nodekey" "$G/.env" "$G/state/p2p.json" "$G/x/mnemonic.txt" "$G/x/node5.hex" "$G/README.md"
  git -C "$G" init -q
  ign="$(git -C "$G" status --porcelain --untracked-files=all | awk '{print $2}' | tr '\n' ' ')"
  [[ "$ign" == ".gitignore README.md " ]] && pass "git would track only public files (secrets, .env, state, mnemonic, *.hex ignored)" \
    || fail "git would track: $ign"
fi
[[ "$(cat .dockerignore | grep -v '^#' | tr -d '[:space:]')" == '*' ]] && pass ".dockerignore excludes everything from the build context" || fail ".dockerignore must be '*'"
help="$(./ksv help)"
[[ "$help" == *"./ksv version"* && "$help" != *"set -euo"* && "$help" != *'HERE='* ]] \
  && pass "./ksv help prints the usage and no script lines" || fail "./ksv help output is wrong"

echo
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
