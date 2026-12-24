# Configuration

All settings live in `.env` (copied from `.env.example`, which documents each one). After a change run
`./ksv configure` (validates and writes `state/`) and `./ksv restart`. `configure` is safe on a running node:
it updates the mounted files in place and tells you when the change needs a restart. `.env` contains no secret; keep
it mode 0600 anyway. `./ksv check` warns otherwise.

## How the configuration is assembled

```
.env  ──────────────┐
network bundle ─────┼──▶ ./ksv configure ──▶ network/            values.env, generated/ (genesis, config)
your peer entry ────┤    (verifies)          state/p2p.json      the effective peer table
extra peers ────────┘                        state/runtime.env   settings for the official scripts
                                             state/validators/   accounts.json (fee recipient), deposit data
```

The containers mount these read-only. The official image's entrypoint turns `state/runtime.env` into
the `server.env` that the core's `net.sh` reads, so the node runs the same command lines as the
network's own servers.

## Network ID and genesis

| Setting | Meaning |
|---|---|
| `KSR_CHAIN_ID` | Network (chain) ID. Must equal `CHAIN_ID` in the bundle's values, `chainId` in the execution genesis and `DEPOSIT_CHAIN_ID` in the consensus config. |
| `KSR_GENESIS_HASH` | The genesis block hash the network announced. `configure` computes the hash from the bundle's `genesis.json` with the official execution client and refuses any other. `status` shows the genesis your running node really uses. |
| `KSR_NETWORK_BUNDLE` | The bundle file (`.tar.gz`) or an unpacked folder, in the layout of the core's `scripts/package.sh network`. |
| `KSR_NETWORK_BUNDLE_SHA256` | Optional, recommended: SHA-256 of the bundle file. |

The genesis files are used exactly as published: they are copied, never edited. Importing a genesis
different from the one already imported is refused (it would be another chain), unless you pass
`--force-new-genesis` after moving the old chain data away.

## Bootstrap nodes and peers

Ksarovar has no public discovery: every node dials the nodes of a **peer table** and every peer must
prove the post-quantum identity the table lists for it. The bundle's `p2p.json` is the network's
table; its entries are the bootstrap nodes.

| Setting | Meaning |
|---|---|
| `KSR_PEERS_FILE` | Use this table instead of the bundle's (same JSON format). |
| `KSR_EXTRA_PEERS_FILE` | Add these entries, e.g. other operators' nodes you have verified (`config/extra-peers.example.json`). |
| `KSR_PEER_ALLOWLIST` | Dial only these entries, e.g. `node1 node3` (empty: all). |
| `KSR_NETRESTRICT_EXTRA` | Extra CIDRs allowed as execution-layer peers. By default only the table's addresses (/32 each) are. |
| `KSR_CHECKPOINT_SYNC_URL` | Optional trusted beacon API to start from a finalized checkpoint (Prysm `--checkpoint-sync-url`). It must serve `/eth/v2/debug/beacon/states/finalized` and `/eth/v2/beacon/blocks/finalized`. Use one you trust: the node takes that state as the truth. Needed when syncing from genesis stalls (TROUBLESHOOTING.md); changing it afterwards needs `./ksv resync`. |

Every entry is validated: `nodeN` names, `enode://<id>@<ipv4>:<port>?pqid=<ML-DSA-44 id>`, and a QUIC
multiaddr with the post-quantum peer ID. If the table has an entry with your node number whose identity
is not yours, `configure` stops: another operator has your number, or your keys changed.

## This server

| Setting | Meaning |
|---|---|
| `KSR_NODE` | Your node number from the coordinator. |
| `P2P_HOST` | The IPv4 address other nodes reach you at (advertised in your enode). After a change: `./ksv keys p2p` (keeps the keys, updates the entry), `./ksv configure`, send the new `state/my-peer.json` to the coordinator. |
| `BIND_ADDRESS` | Local listen address for P2P (`0.0.0.0` or the private/VPN IP). |
| `KSR_RPC_ADDRESS` | JSON-RPC bind address, default `127.0.0.1`. Publish it only through a TLS proxy (`config/nginx-rpc.example.conf`). |
| `KSR_NETWORK_MODE` | `host` (production) or `bridge` (own IP on an existing Docker network: tests, several nodes on one host). |
| `KSR_BRIDGE_NETWORK`, `KSR_BRIDGE_IP`, `KSR_RPC_HOST_PORT` | bridge mode only |

Ports are the network's standard ones (`PORT_OFFSET=0`): 30303/tcp execution P2P, 13100/udp beacon
QUIC; on 127.0.0.1: 8545 JSON-RPC, 8551 Engine API, 3500 beacon API, 4000 validator gRPC, 8080/8180
metrics.

## Rewards

| Setting | Meaning |
|---|---|
| `FEE_RECIPIENT` | Required. Receives the tips of blocks your validators propose; the beacon node needs it even without validators. |
| `KSR_WITHDRAWAL_ADDRESS` | Written into new deposits; receives rewards above 32 KSR and the stake after an exit. Empty: the operator account. Cannot be changed after the deposit. |

## Node software

| Setting | Meaning |
|---|---|
| `KSR_NODE_VERSION` | Official node release to run (image tag). |
| `KSR_NODE_IMAGE_SOURCE` | `pull` (registry, by digest), `load` (image tarball + SHA-256), `build` (official source release + SHA-256, built with its own Dockerfile), `local` (already on this host; verified). |
| `KSR_NODE_IMAGE_REPO`, `KSR_NODE_IMAGE_DIGEST` | pull: repository and the release digest (required). |
| `KSR_NODE_IMAGE_TARBALL`, `KSR_NODE_IMAGE_TARBALL_SHA256` | load |
| `KSR_CORE_SOURCE`, `KSR_CORE_SOURCE_SHA256` | build |

Whatever the source, `install` checks that the execution client, beacon node and validator client
report the release (`ksr<version>`) and that every official script the package uses is in the image.

## Storage and resources

| Setting | Default | Meaning |
|---|---|---|
| `KSR_DATA_DIR` | `./data` | Chain data and the slashing-protection database. Put it on the SSD. Owned by the node user (uid 10001). |
| `KSR_SECRETS_DIR` | `./secrets` | Keys and passwords, mode 0700. May live outside the repository (e.g. `/etc/ksarovar/secrets`). |
| `KSR_BACKUP_DIR` | `./backups` | Backups, mode 0700. Copy them off the server. |
| `KSR_EL_MEMORY`, `KSR_CL_MEMORY`, `KSR_VC_MEMORY` | 6g, 6g, 1g | Container memory limits. |

## Advanced

`KSR_EXTRA_EL_FLAGS`, `KSR_EXTRA_CL_FLAGS`, `KSR_EXTRA_VC_FLAGS` are appended to the official command
lines (`net.sh show el|cl|vc N` in the core shows them). Use them only on the network's advice.
