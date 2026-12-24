#!/usr/bin/env bash
# Example firewall for a validator server (Ubuntu ufw). Review before running it as root.
# Only the two peer-to-peer ports are opened, and only to the network's nodes: Ksarovar has
# no public discovery, so nobody else needs to reach them. JSON-RPC (8545), Engine API (8551),
# beacon API (3500) and gRPC (4000) stay on 127.0.0.1 and are never opened.
set -euo pipefail
PEERS="${PEERS:?set PEERS to the peer IPs, e.g. PEERS='198.51.100.11 198.51.100.12'}"
ufw default deny incoming
ufw default allow outgoing
ufw allow OpenSSH
for ip in $PEERS; do
  ufw allow proto tcp from "$ip" to any port 30303 comment 'ksarovar execution p2p'
  ufw allow proto udp from "$ip" to any port 13100 comment 'ksarovar beacon p2p (QUIC)'
done
ufw enable
ufw status verbose
# Docker note: ports published with `ports:` bypass ufw. This package publishes none in
# host mode (production); bridge mode publishes JSON-RPC on 127.0.0.1 only.
