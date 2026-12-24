#!/usr/bin/env bash
# For the NETWORK COORDINATOR: add an external operator's node to the peer table.
#
#   coordinator/add-peer.sh TABLE ENTRY [--replace]
#
#   TABLE   the network's peer table (core: configs/generated/p2p.json, or the one you publish)
#   ENTRY   the operator's state/my-peer.json (public: enode with ?pqid=, beacon peer ID)
#
# Checks the entry (node name, post-quantum identities on both layers, an IPv4 address),
# refuses a node name that is taken by another identity and an identity that is already
# in the table under another name, keeps TABLE.bak, and prints what to do next. The
# operator's private keys never leave their server: only this public entry is shared.
set -euo pipefail
TABLE="${1:-}"; ENTRY="${2:-}"; REPLACE="${3:-}"
[[ -f "$TABLE" && -f "$ENTRY" ]] || { sed -n '2,13p' "$0"; exit 1; }
python3 -I - "$TABLE" "$ENTRY" "$REPLACE" <<'PY'
import json, re, shutil, sys
table_p, entry_p, replace = sys.argv[1], sys.argv[2], sys.argv[3] == "--replace"
table, entry = json.load(open(table_p)), json.load(open(entry_p))
if len(entry) != 1:
    sys.exit("ENTRY must hold exactly one node (the operator's state/my-peer.json)")
(name, p), = entry.items()
if not re.fullmatch(r"node[1-9][0-9]*", name):
    sys.exit(f"node name must be nodeN, got {name}")
m = re.fullmatch(r"enode://([0-9a-f]{128})@([0-9.]+):([0-9]+)\?pqid=([0-9a-f]{64})", p.get("enode", ""))
if not m:
    sys.exit("enode must be enode://<id>@<ipv4>:<port>?pqid=<ML-DSA-44 id>")
if not re.fullmatch(r"/ip4/[0-9.]+/udp/[0-9]+/quic-v1/p2p/[A-Za-z0-9]+", p.get("cl_multiaddr_pq", "")):
    sys.exit("cl_multiaddr_pq must be the QUIC multiaddr with the post-quantum peer ID")
for k, v in table.items():
    if k != name and (v.get("enode", "").split("@")[0] == p["enode"].split("@")[0] or v.get("cl_pq_peer_id") == p.get("cl_pq_peer_id")):
        sys.exit(f"this identity is already in the table as {k}")
if name in table and table[name] != p and not replace:
    sys.exit(f"{name} is already in the table with another identity or address. If the operator "
             "really changed address or keys, run again with --replace.")
shutil.copyfile(table_p, table_p + ".bak")
table[name] = p
json.dump(dict(sorted(table.items(), key=lambda kv: int(kv[0][4:]))), open(table_p, "w"), indent=2)
print(f"added {name} at {m.group(2)}:{m.group(3)} (backup: {table_p}.bak)")
print(f"""Next, on the coordinator / every existing node:
  1. allow {m.group(2)} through the firewall (30303/tcp, 13100/udp) and in NETRESTRICT
     (server.env), if NETRESTRICT does not already cover it
  2. publish the new table (coordinator/make-bundle.sh) and copy it to every node
  3. on each node: scripts/net.sh peers, then restart ONE node at a time
     (Docker: deploy/docker/ksarovar-docker.sh restart N, one node at a time)
Existing nodes already accept {name}'s connections; the table makes them dial it too.""")
PY
