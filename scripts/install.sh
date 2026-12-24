#!/usr/bin/env bash
# ./ksv install [--version V] [--source pull|load|build|local] [--rebuild] [--skip-host-checks]
#
# 1. checks the host (Docker, Compose, CPU, memory, disk, clock, ports)
# 2. creates .env from .env.example (first run) and the local folders (secrets/ mode 0700)
# 3. gets the OFFICIAL Ksarovar node image KSR_NODE_IMAGE_REPO:VERSION (KSR_NODE_IMAGE_SOURCE)
#    and verifies it: pinned digest / tarball SHA-256 / source SHA-256, and the versions the
#    binaries report (ksr<version> in ksarovar, ksarovar-beacon, ksarovar-validator)
# 4. builds the kit image ksarovar-validator-kit:VERSION-KSV_VERSION (official image + cast)
source "$(dirname "$0")/lib.sh"

VERSION=""; SOURCE=""; REBUILD=0; HOSTCHECK=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --source) SOURCE="$2"; shift 2 ;;
    --rebuild) REBUILD=1; shift ;;
    --skip-host-checks) HOSTCHECK=0; shift ;;
    *) die "unknown option $1 (see ./ksv help)" ;;
  esac
done

if [[ ! -f "$KSV_ROOT/.env" ]]; then
  cp "$KSV_ROOT/.env.example" "$KSV_ROOT/.env"; chmod 600 "$KSV_ROOT/.env"
  step "Created .env from .env.example"
  echo "    Edit it first: at least KSR_NODE_VERSION and the image source (KSR_NODE_IMAGE_SOURCE with its"
  echo "    digest or SHA-256, as the coordinator published them). Then run ./ksv install again."
  exit 0
fi
ksv_load
[[ -n "$VERSION" ]] && { KSR_NODE_VERSION="$VERSION"; NODE_IMAGE="$KSR_NODE_IMAGE_REPO:$VERSION"; KIT_IMAGE="ksarovar-validator-kit:$VERSION-$KSV_VERSION"; }
SOURCE="${SOURCE:-${KSR_NODE_IMAGE_SOURCE:-pull}}"

# ---------------------------------------------------------------------------- 1. host
ver_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]; }
if (( HOSTCHECK )); then
  step "Host checks"
  command -v docker >/dev/null || die "Docker is not installed (docs/HARDWARE.md: install Docker Engine)"
  docker info >/dev/null 2>&1 || die "cannot talk to the Docker daemon (is it running? is your user in the docker group?)"
  cv="$(docker compose version --short 2>/dev/null | sed 's/^v//')" || die "Docker Compose v2 plugin missing"
  ver_ge "$cv" "$KSV_MIN_COMPOSE" || die "Docker Compose $cv is too old; $KSV_MIN_COMPOSE or newer is required"
  ok "Docker $(docker version --format '{{.Server.Version}}'), Compose $cv"
  os="$(uname -s)"; arch="$(docker version --format '{{.Server.Arch}}')"
  [[ "$arch" == amd64 || "$arch" == arm64 ]] || die "unsupported Docker architecture $arch (amd64 or arm64)"
  if [[ "$os" == Linux ]]; then ok "Linux $(uname -r), $arch"; else warn "$os host: fine for tests, production validators run on Linux (docs/HARDWARE.md)"; fi
  cpus="$(docker info --format '{{.NCPU}}')"; mem=$(( $(docker info --format '{{.MemTotal}}') / 1024 / 1024 / 1024 ))
  (( cpus >= 4 )) && ok "$cpus CPU cores" || warn "$cpus CPU cores available to Docker; 4 or more recommended"
  (( mem >= 15 )) && ok "${mem} GiB memory" || warn "${mem} GiB memory available to Docker; 16 GiB recommended (8 GiB minimum)"
  mkdir -p "$DATA"
  free_gb=$(( $(df -Pk "$DATA" | awk 'NR==2{print $4}') / 1024 / 1024 ))
  (( free_gb >= 100 )) && ok "${free_gb} GB free for chain data ($DATA)" || warn "${free_gb} GB free at $DATA; start with at least 100 GB of SSD"
  if command -v timedatectl >/dev/null; then
    [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]] && ok "clock synchronised (NTP)" \
      || warn "clock not NTP-synchronised: proof of stake needs correct time (timedatectl set-ntp true)"
  else
    info "clock: check that NTP is on (validators that are late miss their duties)"
  fi
  if [[ "$os" == Linux && "$KSR_NETWORK_MODE" == host ]] && command -v ss >/dev/null; then
    for p in 30303/tcp 13100/udp 8545/tcp 8551/tcp 3500/tcp 4000/tcp; do
      proto="${p#*/}"; port="${p%/*}"
      if ss -H -ln"${proto:0:1}" "sport = :$port" 2>/dev/null | grep -q .; then
        running el && continue
        warn "port $p already in use on this host (another node or service?)"
      fi
    done
  fi
fi

# ---------------------------------------------------------------------------- 2. folders
step "Local folders"
secure_dir "$SECRETS"; secure_dir "$BACKUPS"; mkdir -p "$DATA" "$STATE" "$KSV_ROOT/downloads"
ok "secrets $SECRETS (0700), data $DATA, backups $BACKUPS (0700)"

# ---------------------------------------------------------------------------- 3. node image
sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
check_sha() { # file expected label
  [[ -n "$2" ]] || die "$3: no SHA-256 given (set it in .env, as published with the release)"
  local got; got="$(sha256_of "$1")"
  [[ "$got" == "${2#sha256:}" ]] || die "$3: SHA-256 mismatch: got $got, expected ${2#sha256:}. Do not use this file."
  ok "$3 SHA-256 verified"
}

step "Official node image $NODE_IMAGE (source: $SOURCE)"
case "$SOURCE" in
  pull)
    # A tag can be moved; the digest cannot. Pull by digest only.
    [[ "${KSR_NODE_IMAGE_DIGEST:-}" =~ ^sha256:[0-9a-f]{64}$ ]] \
      || die "KSR_NODE_IMAGE_DIGEST must be the release's image digest (sha256:...), as published by the network"
    docker pull "$KSR_NODE_IMAGE_REPO@$KSR_NODE_IMAGE_DIGEST"
    docker tag "$KSR_NODE_IMAGE_REPO@$KSR_NODE_IMAGE_DIGEST" "$NODE_IMAGE"
    ok "pulled by digest $KSR_NODE_IMAGE_DIGEST" ;;
  load)
    f="$(abspath "${KSR_NODE_IMAGE_TARBALL:?set KSR_NODE_IMAGE_TARBALL in .env}")"
    [[ -f "$f" ]] || die "image tarball $f not found"
    check_sha "$f" "${KSR_NODE_IMAGE_TARBALL_SHA256:-}" "image tarball $(basename "$f")"
    docker load -i "$f" | sed 's/^/    /'
    docker image inspect "$NODE_IMAGE" >/dev/null 2>&1 || die "the tarball does not contain $NODE_IMAGE" ;;
  build)
    src="$(abspath "${KSR_CORE_SOURCE:?set KSR_CORE_SOURCE in .env (official source release tarball or folder)}")"
    if [[ -f "$src" ]]; then
      check_sha "$src" "${KSR_CORE_SOURCE_SHA256:-}" "source release $(basename "$src")"
      if tar -tzf "$src" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then die "source release contains unsafe paths (absolute or ..): not extracting it"; fi
      bdir="$KSV_ROOT/.build/core-$KSR_NODE_VERSION"; rm -rf "$bdir"; mkdir -p "$bdir"
      tar -xzf "$src" -C "$bdir" --no-same-owner
    elif [[ -d "$src" ]]; then
      bdir="$src"; warn "building from a folder: its content is not checksum-verified"
    else
      die "KSR_CORE_SOURCE $src not found"
    fi
    [[ -f "$bdir/deploy/docker/Dockerfile" ]] || die "$src is not a Ksarovar core source release (no deploy/docker/Dockerfile)"
    info "building with the release's own deploy/docker/Dockerfile (first build: 15-30 minutes)"
    DOCKER_BUILDKIT=1 docker build -f "$bdir/deploy/docker/Dockerfile" -t "$NODE_IMAGE" "$bdir" ;;
  local)
    docker image inspect "$NODE_IMAGE" >/dev/null 2>&1 || die "$NODE_IMAGE is not on this Docker host" ;;
  *) die "KSR_NODE_IMAGE_SOURCE must be pull, load, build or local, not '$SOURCE'" ;;
esac

# The binaries must report the release they are tagged with.
base="${KSR_NODE_VERSION%%-*}"
out="$(docker run --rm --network none --entrypoint sh "$NODE_IMAGE" -c '
  set -e
  for f in scripts/env.sh scripts/net.sh scripts/validator-keys.sh scripts/deposit.sh scripts/validator-status.sh \
           deploy/docker/entrypoint.sh deploy/docker/node.sh deploy/docker/healthcheck.sh \
           bin/ksarovar bin/ksarovar-beacon bin/ksarovar-validator bin/ksarovar-prysmctl bin/ksarovar-valkeys \
           bin/ksr-wallet bin/ksr-p2pkeys bin/ksr-check; do
    [ -e "/opt/ksarovar/$f" ] || { echo "MISSING $f"; exit 1; }
  done
  echo "EL $(ksarovar version | sed -n "s/^Version: //p")"
  echo "CL $(HOME=/tmp ksarovar-beacon --version | head -1)"
  echo "VC $(HOME=/tmp ksarovar-validator --version | head -1)"')" || die "$NODE_IMAGE is not a complete Ksarovar node image: $out"
echo "$out" | sed 's/^/    /'
for l in EL CL VC; do
  echo "$out" | grep "^$l " | grep -q "ksr$base" || die "$NODE_IMAGE: $l does not report release ksr$base"
done
ok "node image $NODE_IMAGE is release $base ($(docker image inspect -f '{{.Id}}' "$NODE_IMAGE" | cut -c1-19))"
[[ "$base" == "$KSV_TESTED_NODE_VERSION" ]] || warn "this package release was tested with node $KSV_TESTED_NODE_VERSION, not $base (docs/UPGRADES.md)"

# ---------------------------------------------------------------------------- 4. kit image
step "Kit image $KIT_IMAGE"
if (( REBUILD )) || ! docker image inspect "$KIT_IMAGE" >/dev/null 2>&1 \
   || [[ "$(docker image inspect -f '{{index .Config.Labels "io.ksarovar.node-image"}}' "$KIT_IMAGE")" != "$NODE_IMAGE" ]]; then
  DOCKER_BUILDKIT=1 docker build -q -f "$KSV_ROOT/Dockerfile" \
    --build-arg "KSR_NODE_IMAGE=$NODE_IMAGE" --build-arg "FOUNDRY_VERSION=$FOUNDRY_VERSION" \
    --build-arg "FOUNDRY_SHA256_LINUX_AMD64=$FOUNDRY_SHA256_LINUX_AMD64" \
    --build-arg "FOUNDRY_SHA256_LINUX_ARM64=$FOUNDRY_SHA256_LINUX_ARM64" \
    -t "$KIT_IMAGE" "$KSV_ROOT" | sed 's/^/    /'
fi
cast_v="$(docker run --rm --network none --entrypoint cast "$KIT_IMAGE" --version | head -1)"
ok "kit image ready ($cast_v)"

cat <<EOF

Next:
  1. edit .env (KSR_NODE, P2P_HOST, KSR_GENESIS_HASH, KSR_NETWORK_BUNDLE, FEE_RECIPIENT)
  2. ./ksv configure            import and verify the network
  3. ./ksv keys init            node identity + Engine API secret (+ ./ksv keys operator)
EOF
