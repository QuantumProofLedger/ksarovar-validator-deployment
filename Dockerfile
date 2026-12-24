# syntax=docker/dockerfile:1
# Validator kit image: the OFFICIAL Ksarovar node image, unchanged, plus Foundry `cast`.
#
#   scripts/install.sh builds it (ksv install). Manually:
#   docker build --build-arg KSR_NODE_IMAGE=ksarovar-node:0.2.0 \
#     --build-arg FOUNDRY_SHA256_LINUX_AMD64=... --build-arg FOUNDRY_SHA256_LINUX_ARM64=... \
#     -t ksarovar-validator-kit:0.2.0-1.0.0 .
#
# Why a derived image at all: the node processes (execution client, beacon node,
# validator client), their command lines (scripts/net.sh) and the validator tools
# (validator-keys.sh, deposit.sh, validator-status.sh, ksarovar-valkeys, ksr-wallet,
# ksr-p2pkeys, ksr-check) all come from the official image. Only `cast`, which the
# official deposit.sh needs and the node image does not ship, is added. Nothing of the
# node image is replaced, and nothing is copied from this repository (.dockerignore: *).

ARG KSR_NODE_IMAGE=ksarovar-node:0.2.0

FROM debian:bookworm-slim AS foundry
ARG FOUNDRY_VERSION=v1.10.1
ARG FOUNDRY_SHA256_LINUX_AMD64
ARG FOUNDRY_SHA256_LINUX_ARM64
ARG TARGETARCH
RUN set -eu; \
    apt-get update; apt-get install -y --no-install-recommends ca-certificates curl; \
    rm -rf /var/lib/apt/lists/*; \
    case "$TARGETARCH" in \
      amd64) sum="$FOUNDRY_SHA256_LINUX_AMD64" ;; \
      arm64) sum="$FOUNDRY_SHA256_LINUX_ARM64" ;; \
      *) echo "unsupported architecture $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    [ -n "$sum" ] || { echo "no pinned SHA-256 for foundry linux-$TARGETARCH" >&2; exit 1; }; \
    f="foundry_${FOUNDRY_VERSION}_linux_${TARGETARCH}.tar.gz"; \
    curl -fsSL --proto '=https' --tlsv1.2 -o "/tmp/$f" \
      "https://github.com/foundry-rs/foundry/releases/download/${FOUNDRY_VERSION}/$f"; \
    echo "$sum  /tmp/$f" | sha256sum -c -; \
    mkdir /foundry; tar -xzf "/tmp/$f" -C /foundry cast; \
    /foundry/cast --version

FROM ${KSR_NODE_IMAGE}
ARG KSR_NODE_IMAGE
ARG FOUNDRY_VERSION
COPY --from=foundry --chmod=755 /foundry/cast /opt/ksarovar/bin/cast
LABEL org.opencontainers.image.title="ksarovar-validator-kit" \
      org.opencontainers.image.description="Official Ksarovar node image + Foundry cast, for validator-deployment" \
      io.ksarovar.node-image="${KSR_NODE_IMAGE}" \
      io.ksarovar.foundry-version="${FOUNDRY_VERSION}"
# Entrypoint, user, health check script and roles (el | cl | vc | status | tool) are the
# node image's own.
