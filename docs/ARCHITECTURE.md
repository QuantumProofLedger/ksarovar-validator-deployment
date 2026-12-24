# Architecture

## Goals and the rules that follow from them

| Goal | Rule in this package |
|---|---|
| Independent of the core repository | No core source in this repository. It consumes two published artifacts: the **official node image** (one release of the core) and the **network bundle** (the coordinator's public configuration). |
| One implementation of the protocol | No consensus, key, deposit or status logic here. Every such step runs the core's own tool from the official image: `net.sh` (command lines), `validator-keys.sh`, `deposit.sh`, `validator-status.sh`, `ksr-p2pkeys`, `ksr-wallet`, `ksr-check`, `ksarovar-prysmctl`. |
| Genesis untouched | Genesis files are copied as published and verified (checksums, network ID, `ksr-check`, the genesis hash computed by the execution client). Nothing writes to them. |
| No secrets in the repository | Keys are created on the operator's server, into git-ignored folders, and never baked into images. |
| Same behaviour as the network's own servers | The node runs with the core's own Docker entrypoint and `net.sh` command lines, the same as the core's `deploy/docker` deployment. |

## Pieces

```
                       ┌──────────────────────── official release (core) ───────────────────────┐
                       │ ksarovar-node:<version>  (deploy/docker/Dockerfile of the core)          │
                       │   ksarovar (geth fork) · ksarovar-beacon · ksarovar-validator (Prysm)    │
                       │   ksarovar-prysmctl · ksarovar-valkeys · ksr-p2pkeys · ksr-wallet · ...  │
                       │   scripts/ net.sh validator-keys.sh deposit.sh validator-status.sh ...   │
                       │   entrypoint: el | cl | vc | pause | tool,  healthcheck.sh               │
                       └───────────────────────────────┬─────────────────────────────────────────┘
                                                       │ FROM (unchanged)
                       ┌───────────────────────────────▼──────────────────┐
  this package ──────▶ │ ksarovar-validator-kit:<version>-<pkg>           │  + Foundry cast (pinned by SHA-256),
  (Dockerfile)         │                                                  │    which deposit.sh needs
                       └───────────────────────────────┬──────────────────┘
                                                       │
  coordinator ───▶ network bundle (values.env, genesis, config.yaml, p2p.json, SHA256SUMS)
                                                       │ ./ksv configure: verify, install
                                                       ▼
 ┌───────────────────────────────── operator's server (compose.yml) ───────────────────────────────┐
 │  el  ── Engine API (JWT, 127.0.0.1:8551) ──  cl  ── gRPC/REST (127.0.0.1:4000/3500) ──  vc        │
 │  30303/tcp  ◀── static peers, PQ identities ──▶ the network's nodes ◀──  13100/udp QUIC            │
 │  ./data (chain data, slashing DB)    ./secrets (keys, 0700)    ./state, ./network (config)       │
 └──────────────────────────────────────────────────────────────────────────────────────────────────┘
```

## Containers

| Service | Role | Gets | Health check |
|---|---|---|---|
| `el` | execution client (`ksarovar`) | node identity (EL), JWT secret | `eth_chainId` = network ID |
| `cl` | beacon node (`ksarovar-beacon`) | node identity (CL), JWT secret | `/eth/v1/node/health` 200/206 |
| `vc` | validator client (`ksarovar-validator`), profile `validator` | wallet + its password | `/healthz` |
| `netns` | bridge mode only: holds the network namespace (IP, published RPC port) | nothing | |
| *tool* (one-off `docker run`) | key generation, deposits, status, exports | what the step needs, often no network | |

Start order: `el` healthy → `cl` → `cl` healthy → `vc`. All share one network namespace (the host's in
host mode, `netns`'s in bridge mode), so they reach each other on 127.0.0.1 exactly like a native node,
and every API stays private.

The official entrypoint: reads `/config` (values, generated, p2p.json, validators) and the per-node
secrets, writes the `server.env` that `net.sh` expects, copies the secrets to a private tmpfs, fixes
ownership of `/data`, drops to uid 10001 and `exec`s the `net.sh` command line under `tini`.

## Why these choices

**Docker Compose and the official image rather than a binary installer.** Pinned, verifiable
binaries; the same image the core tests; restart policies, health checks, log rotation and resource
limits from Compose; identical layout on every Linux distribution.

**A thin kit image instead of a new node image.** The only thing missing from the official image for
the operator journey is Foundry's `cast`, which the core's `deposit.sh` needs. Adding it in a
`FROM official` layer keeps every node binary bit-for-bit the release's. `pull_policy: never` makes
sure nothing else is ever pulled under that name.

**Host networking by default.** P2P peers must reach the advertised address and port directly (no
NAT rewriting of the QUIC connection IDs or of the enode), and host networking avoids Docker's
userland proxy for UDP. Bridge mode gives a node its own IP on a Docker network; it is used by the
tests and suits several nodes on one host.

**Static peers instead of discovery.** That is how Ksarovar runs today (`--nodiscover`,
`--no-discovery`): every peer is listed with its post-quantum identity, and `NETRESTRICT` limits
execution-layer peers to the listed addresses. Joining therefore needs the coordinator to add the new
node's public entry to the table the other nodes use (COORDINATOR.md). The new node dials the
existing nodes, which accept it inbound once they know its identity.

**`state/runtime.env` generated, `.env` edited.** The operator edits one documented file; `configure`
validates it and writes exactly the variables the core's entrypoint and `net.sh` read. A mistake is
caught before the node starts, not as a crash loop.

## Data and trust boundaries

| Path | Written by | Mounted into | Notes |
|---|---|---|---|
| `network/` | `configure` from the bundle | el, cl, vc (read-only) | public; verified |
| `state/p2p.json` | `configure` | el, cl (read-only) | public peer table |
| `state/runtime.env` | `configure` | all, as environment | no secrets |
| `state/validators/` | `configure`, `keys` | cl, vc, tool | fee recipient, deposit data: public |
| `secrets/p2p`, `secrets/jwt.hex` | `keys init` | el, cl (read-only, per file) | private |
| `secrets/validators/nodeN/assigned/prysm`, `wallet-password.txt` | `keys validator` | vc (read-only) | private |
| `secrets/validators/*/mnemonic.txt` | `keys validator/add` | **nothing** | remove after backup |
| `secrets/operator` | `keys operator` | tool, during `register` only | private |
| `data/` | the node (uid 10001) | el, cl, vc | chain data, slashing DB |

## Compatibility

`versions.env` records the node release this package version was tested with
(`KSV_TESTED_NODE_VERSION`). `install` refuses an image whose binaries do not report the requested
release, and fails early if an official script the package uses is missing from the image.
