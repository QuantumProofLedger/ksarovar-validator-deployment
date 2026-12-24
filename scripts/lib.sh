#!/usr/bin/env bash
# Shared helpers for ./ksv and scripts/*.sh. Sourced, never run.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
set -euo pipefail

KSV_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$KSV_ROOT/state"            # generated runtime configuration (written by configure)
NETDIR="$KSV_ROOT/network"         # the imported, verified network bundle (public files)

if [[ -t 1 ]]; then B=$'\e[1m'; R=$'\e[31m'; Y=$'\e[33m'; G=$'\e[32m'; NC=$'\e[0m'; else B=; R=; Y=; G=; NC=; fi
step() { echo "${B}==> $*${NC}"; }
info() { echo "    $*"; }
ok()   { echo "    ${G}ok${NC}  $*"; }
warn() { echo "    ${Y}WARN${NC} $*" >&2; }
die()  { echo "${R}ERROR:${NC} $*" >&2; exit 1; }

# Absolute path of a setting that may be relative to the repository root.
abspath() { local p="$1"; [[ "$p" == /* ]] || p="$KSV_ROOT/${p#./}"; echo "$p"; }

# Load versions.env and .env. Every script calls this first.
ksv_load() {
  [[ -f "$KSV_ROOT/versions.env" ]] || die "versions.env missing: this is not a complete validator-deployment checkout"
  set -a
  # shellcheck source=/dev/null
  source "$KSV_ROOT/versions.env"
  if [[ -f "$KSV_ROOT/.env" ]]; then
    # shellcheck source=/dev/null
    source "$KSV_ROOT/.env"
  elif [[ "${1:-}" != --no-env ]]; then
    set +a; die "no .env: run ./ksv install (or cp .env.example .env) and edit it"
  fi
  set +a
  KSR_NODE="${KSR_NODE:-}"
  KSR_NODE_VERSION="${KSR_NODE_VERSION:-$KSV_TESTED_NODE_VERSION}"
  KSR_NETWORK_MODE="${KSR_NETWORK_MODE:-host}"
  KSR_NODE_IMAGE_REPO="${KSR_NODE_IMAGE_REPO:-ksarovar-node}"
  SECRETS="$(abspath "${KSR_SECRETS_DIR:-./secrets}")"
  DATA="$(abspath "${KSR_DATA_DIR:-./data}")"
  BACKUPS="$(abspath "${KSR_BACKUP_DIR:-./backups}")"
  NODE_IMAGE="$KSR_NODE_IMAGE_REPO:$KSR_NODE_VERSION"
  KIT_IMAGE="ksarovar-validator-kit:$KSR_NODE_VERSION-$KSV_VERSION"
  PROJECT="ksv-node$KSR_NODE"
  export KSV_VERSION KSR_NODE_VERSION
}

need_node() { [[ "$KSR_NODE" =~ ^[1-9][0-9]*$ ]] || die "KSR_NODE in .env must be your node number (from the coordinator), not '$KSR_NODE'"; }
is_addr()   { [[ "$1" =~ ^0x[0-9a-fA-F]{40}$ ]]; }
is_ipv4()   { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

# Compose with this repository's files and the right profiles.
dc() {
  local profiles=()
  [[ "$KSR_NETWORK_MODE" == bridge ]] && profiles+=(bridge)
  has_wallet && profiles+=(validator)
  if [[ "$KSR_NETWORK_MODE" == bridge ]]; then export KSV_COMPOSE_NETWORK_MODE="service:netns"; else export KSV_COMPOSE_NETWORK_MODE=host; fi
  COMPOSE_PROFILES="$(IFS=,; echo "${profiles[*]-}")" \
    docker compose --project-directory "$KSV_ROOT" -f "$KSV_ROOT/compose.yml" \
      --env-file "$KSV_ROOT/versions.env" --env-file "$KSV_ROOT/.env" "$@"
}

has_wallet() {
  [[ -n "${KSR_NODE:-}" && -d "$SECRETS/validators/node$KSR_NODE/assigned/prysm" && -f "$SECRETS/validators/node$KSR_NODE/wallet-password.txt" ]]
}
container() { echo "$PROJECT-$1-1"; }
running()   { [[ "$(docker inspect -f '{{.State.Running}}' "$(container "$1")" 2>/dev/null)" == true ]]; }

# The network a tool container joins to reach this node's RPC / beacon API on 127.0.0.1.
node_net() {
  if [[ "$KSR_NETWORK_MODE" == bridge ]]; then echo "container:$(container netns)"; else echo host; fi
}

# Run an official Ksarovar tool or script in the kit image, against a profile folder made
# of this repository's files (the layout the core's scripts/env.sh expects with KSR_PROFILE):
#   /profile/values.env  /profile/generated (read-only)  /profile/validators  /profile/secrets
# As the calling user (files it writes belong to you), read-only root, no capabilities.
#   tool [--net none|node|host] [--tty] [--as-node] [-v SRC:DST[:ro]]... -- COMMAND STRING
tool() {
  local net=none tty=() user vols=()
  user="$(id -u):$(id -g)"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --net) case "$2" in node) net="$(node_net)" ;; *) net="$2" ;; esac; shift 2 ;;
      --tty) [[ -t 0 && -t 1 ]] && tty=(-t); shift ;;
      --as-node) user=10001:10001; shift ;;   # files in the data folder belong to the node user
      -v) vols+=(-v "$2"); shift 2 ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  # The network files exist after ./ksv configure; account creation works without them.
  local prof=()
  [[ -f "$NETDIR/values.env" ]] && prof=(-v "$NETDIR/values.env:/profile/values.env:ro" -v "$NETDIR/generated:/profile/generated:ro")
  mkdir -p "$STATE/validators"; secure_dir "$SECRETS"
  docker run --rm -i ${tty[@]+"${tty[@]}"} --network "$net" --user "$user" \
    --read-only --cap-drop ALL --security-opt no-new-privileges:true \
    --tmpfs /tmp:rw,exec,mode=1777,size=256m --tmpfs /opt/ksarovar/.toolchain/home:rw,mode=1777,size=16m \
    -e KSR_PROFILE=/profile -e KSR_TMPDIR=/tmp -e HOME=/opt/ksarovar/.toolchain/home \
    ${prof[@]+"${prof[@]}"} -v "$STATE/validators:/profile/validators" -v "$SECRETS:/profile/secrets" \
    ${vols[@]+"${vols[@]}"} --entrypoint /bin/bash "$KIT_IMAGE" -c "$*"
}

# JSON-RPC / beacon REST of this node, from inside its execution container.
rpc() {
  docker exec -u 10001 "$(container el)" curl -s -m 5 -H 'content-type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" http://127.0.0.1:8545 2>/dev/null
}
beacon() { docker exec -u 10001 "$(container cl)" curl -s -m 5 "http://127.0.0.1:3500$1" 2>/dev/null; }
jget()   { python3 -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1:]: d=d[int(k)] if isinstance(d,list) else d[k]
print(d)' "$@"; }

need_configured() {
  [[ -f "$STATE/runtime.env" && -f "$STATE/p2p.json" && -f "$NETDIR/values.env" ]] || die "not configured: run ./ksv configure"
}
need_kit() {
  docker image inspect "$KIT_IMAGE" >/dev/null 2>&1 || die "image $KIT_IMAGE not found: run ./ksv install"
}

# Ask before something irreversible, unless --yes / KSV_YES=1.
confirm() {
  [[ "${KSV_YES:-0}" == 1 ]] && return 0
  local a; read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]
}

secure_dir() { mkdir -p "$1"; chmod 700 "$1"; }
