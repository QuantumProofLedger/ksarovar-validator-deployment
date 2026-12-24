# validator-deployment

Run a **Ksarovar validator node** on your own Linux server with Docker, and join an existing
Ksarovar network as an external validator.

This package is independent of the Ksarovar core repository. It contains no blockchain code:

* the node software is the **official Ksarovar node release** (Docker image `ksarovar-node:<version>`):
  the execution client, beacon node and validator client, with the core's own command lines;
* keys are made and deposits are sent with the **official tools and scripts** that ship in that image
  (`validator-keys.sh`, `deposit.sh`, `validator-status.sh`, `ksr-p2pkeys`, `ksr-wallet`, `ksr-check`);
* the genesis is taken **unchanged** from the network and verified before it is used.

What this package adds: a hardened Docker Compose setup, verification of everything you download,
local key generation and storage, and scripts for every step of a validator's life (install, configure,
keys, register, start, stop, status, upgrade, backup, exit).

> **Ksarovar is post-quantum.** Accounts, transactions, node identities and validator signatures use
> ML-DSA-44 (FIPS 204). Ethereum keys, wallets (MetaMask) and deposit tools do not work here. Everything
> you need is in the node image.

---

## Contents

1. [What you need](#1-what-you-need)
2. [Step-by-step deployment](#2-step-by-step-deployment)
3. [Everyday commands](#3-everyday-commands)
4. [What is where](#4-what-is-where)
5. [Security in short](#5-security-in-short)
6. [Documentation](#6-documentation)

---

## 1. What you need

| | Minimum | Recommended |
|---|---|---|
| Server | Linux x86-64 or ARM64 (Ubuntu 24.04 LTS tested in the core docs) | dedicated server or VM |
| CPU / memory | 4 cores, 8 GB | 4+ cores, 16 GB |
| Disk | 100 GB SSD | 250 GB NVMe SSD, monitored |
| Network | a fixed IPv4 address the other nodes can reach; 30303/tcp and 13100/udp open to them | low-latency link, unmetered |
| Clock | NTP-synchronised | chrony or systemd-timesyncd |
| Software | Docker Engine 24+, Compose v2.24+, python3, openssl, curl | |
| Stake | 32 KSR per validator, plus a little for fees | |

Details and the reasons: [docs/HARDWARE.md](docs/HARDWARE.md).

From the **network coordinator** (the people who run the network) you need:

1. a **node number** (for example `5`), unique in the network;
2. the **network bundle** `ksarovar-network-*.tar.gz` and its SHA-256;
3. the **genesis hash**, announced through a channel you trust;
4. the **node release** to run (for example `0.2.0`) and where its image comes from (registry, tarball or source release);
5. that they **allow your server's IP** to their nodes (firewall and `NETRESTRICT`).

You send them only **public** information: your server's IP and the file `state/my-peer.json` (step 6).

---

## 2. Step-by-step deployment

The commands below run on your server, as a normal user that may use Docker
(`sudo usermod -aG docker $USER`, then log in again). Example values: node number `5`,
server IP `203.0.113.25`, node release `0.2.0`.

### Step 1: Get the package

```bash
git clone <URL of validator-deployment> validator-deployment   # or unpack the release tarball
cd validator-deployment
./ksv help
```

### Step 2: Install (host checks + official node image)

```bash
./ksv install
```

The first run creates `.env` from `.env.example`. Edit the node image section first (`KSR_NODE_VERSION`,
`KSR_NODE_IMAGE_SOURCE` and its checksum or digest, as the coordinator published them), then run
`./ksv install` again. It checks the host (Docker, Compose, CPU, memory, disk, clock, ports), gets the
official node image and verifies it. That means the pinned digest or SHA-256, and that the three
binaries report the release you asked for. It then builds the small kit image (official image + Foundry
`cast`, checksum-pinned).

```text
==> Official node image ksarovar-node:0.2.0 (source: load)
    ok  image tarball ksarovar-node-0.2.0.tar SHA-256 verified
    EL 1.17.11-stable-ksr0.2.0
    CL beacon-chain version Prysm/v7.3.2-ksr0.2.0/ksarovar-a55cd5ddbab1. Built at: reproducible
    ok  node image ksarovar-node:0.2.0 is release 0.2.0
==> Kit image ksarovar-validator-kit:0.2.0-1.0.0
    ok  kit image ready (cast Version: 1.10.1)
```

### Step 3: Create your operator account

Your **operator account** pays the deposits, receives the fees of the blocks you propose and (by
default) your rewards and stake (the withdrawal address).

```bash
./ksv keys operator
#     ok  address 0xd9534598958bc15F1726b2c09AbE8D20D7C88233
```

If you already have a Ksarovar account under your control (for example in the Ksarovar Wallet), you can
use its address instead and skip this step; you then need its keystore only for `./ksv register`.

### Step 4: Edit `.env`

```bash
nano .env
```

The essential settings:

```bash
KSR_NODE=5                                     # from the coordinator
KSR_NODE_VERSION=0.2.0                         # official node release
KSR_CHAIN_ID=8897                              # network ID
KSR_GENESIS_HASH=0xd02a21ed…489140             # as announced by the network
KSR_NETWORK_BUNDLE=./downloads/ksarovar-network-d02a21ed.tar.gz
KSR_NETWORK_BUNDLE_SHA256=5f77365902d7…        # as published with the bundle
P2P_HOST=203.0.113.25                          # your server's IP, as the other nodes see it
FEE_RECIPIENT=0xd9534598958bc15F1726b2c09AbE8D20D7C88233
KSR_WITHDRAWAL_ADDRESS=                        # empty = the operator account
```

Every setting is explained in `.env.example` and [docs/CONFIGURATION.md](docs/CONFIGURATION.md).

### Step 5: Import and verify the network

```bash
./ksv configure
```

Nothing is installed unless every check passes:

```text
==> Network bundle
    ok  bundle SHA-256 verified
    ok  bundle SHA256SUMS: 14 files verified
==> Network ID
    ok  network ID 8897 in values.env, genesis.json and config.yaml
==> Genesis (official tools)
    ksr-check: 25 passed, 0 failed
    ok  genesis hash 0xd02a21ed…489140 (computed by ksarovar from genesis.json)
==> Peer table (bootstrap nodes and peers)
    ok  4 peer(s): node1 node2 node3 node4
    ok  execution-layer peers limited to 198.51.100.11/32,198.51.100.12/32,…
```

### Step 6: Create the node keys and send your public entry to the coordinator

```bash
./ksv keys init
```

This creates your node identity (secp256k1 + ML-DSA-44 keys for both layers) and the Engine API
secret in `secrets/`, and writes your **public** peer entry to `state/my-peer.json`. Send that file
to the coordinator. They add it to the network's peer table (`coordinator/add-peer.sh`) so that the
other nodes also dial you, and allow your IP. The existing nodes already accept connections from you
before that.

### Step 7: Open the firewall and start

Open only the two peer-to-peer ports, and only to the network's nodes
([config/firewall-ufw.example.sh](config/firewall-ufw.example.sh)):

```bash
sudo PEERS="198.51.100.11 198.51.100.12 198.51.100.13 198.51.100.14" bash config/firewall-ufw.example.sh
./ksv start
./ksv status
```

```text
==> Execution layer
    network ID 8897
    block 199, 4 peer(s)
    ok  genesis 0xd02a21ed…489140 (as announced)
==> Beacon chain
    head slot 426, sync distance 0, synced
    4 peer(s)
    justified epoch 12, finalized epoch 11
```

Wait until it says **synced** and the block number keeps growing. Without validator keys the node is
a full node: it follows and verifies the chain.

If the beacon node stays at `head slot 0` for more than a few minutes, start it from a checkpoint
instead: set `KSR_CHECKPOINT_SYNC_URL` to the coordinator's checkpoint endpoint, then `./ksv configure`,
`./ksv resync` and `./ksv start` ([docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)).

### Step 8: Create your validator keys

```bash
./ksv keys validator 2          # 2 validators = 64 KSR of stake
```

It shows the withdrawal address and asks you to confirm. **This address can never be changed.**
You get a new 24-word mnemonic, a validator wallet and the deposit data
(`state/validators/deposits/node5.json`, public).

**Back up the mnemonic offline now**, then remove it from the server:

```bash
cat secrets/validators/node5/mnemonic.txt     # write it on paper / store it encrypted offline
./ksv keys remove-mnemonic
```

Better still, generate the keys on an offline computer with this package and copy only the
wallet to the server ([docs/SECURITY.md](docs/SECURITY.md#generating-validator-keys-offline)).

### Step 9: Start the validator client

```bash
./ksv start
```

The validator client starts once the beacon node is healthy and waits for its validators to be
activated. **Run your validator keys on this one node only.** Two validator clients with the same key
get it slashed.

### Step 10: Register: send the deposits

Fund the operator account with 32 KSR per validator plus about 0.1 KSR per deposit for fees, then:

```bash
./ksv register
```

The official `deposit.sh` checks the chain ID, the deposit contract, the fork version of your deposit
data, that none of your keys is already a validator and your balance, and asks before it sends one
ML-DSA-44-signed transaction per validator:

```text
==> Checks
    chain ID 8897
    deposit contract 0x00000000219ab540356cBB839Cbe05303d7705Fa (ML-DSA-44 validators, code hash 0xbd025f60..)
    payer 0xd9534598958bc15F1726b2c09AbE8D20D7C88233 balance 70.000000000000000000 KSR
==> Sending
    0x2b1346bf41f72431..  32 KSR  tx 0x2edbbfcd25cc…  block 207
    0x510067696c828890..  32 KSR  tx 0xdf6e3e0bf339…  block 208
```

### Step 11: Watch your validators become active

```bash
./ksv status
```

```text
==> Validators (official scripts/validator-status.sh)
    head slot 833 (epoch 26), justified epoch 25, finalized epoch 24
    pubkey                index status                    balance KSR  details
    0x2b1346bf41f72431..     64 active_ongoing           32.000332171  eligible epoch 17, activation epoch 23
    0x510067696c828890..     65 active_ongoing           31.999982650  eligible epoch 17, activation epoch 23
    0x65a8a83d84fca63a..     66 active_ongoing           32.000000000  eligible epoch 20, activation epoch 26
```

(Real output from the test node, 2026-12-23. Validator 66 had just become active.)

The stages are `pending deposit` → `pending_initialized` → `pending_queued` → `active_ongoing`, about
1 to 1.5 hours in total ([docs/REGISTRATION.md](docs/REGISTRATION.md)). Once active, the balance grows
every epoch (6.4 minutes).

### Step 12: Back up and keep it running

```bash
./ksv backup --secrets      # slashing protection + settings + encrypted secrets (no mnemonic)
./ksv check                 # health and safety review
```

Docker restarts crashed processes and starts the node after a reboot (`sudo systemctl enable docker`).
Upgrades: `./ksv upgrade 0.2.1` ([docs/UPGRADES.md](docs/UPGRADES.md)).

---

## 3. Everyday commands

| Task | Command |
|---|---|
| Status: health, peers, sync, finality, validators | `./ksv status` |
| Logs (all / one process) | `./ksv logs`, `./ksv logs cl --tail 500` |
| Stop (graceful, data kept) | `./ksv stop` |
| Stop only the validator client | `./ksv stop vc` |
| Start | `./ksv start` (`--no-validator`: full node only) |
| Restart | `./ksv restart`, `./ksv restart cl` |
| Apply changed settings | edit `.env`, `./ksv configure`, `./ksv restart` |
| Health and safety review | `./ksv check` |
| More validators on this node | `./ksv keys add batch2 4`, `./ksv register --set batch2`, `./ksv keys import batch2` |
| Upgrade / roll back | `./ksv upgrade 0.2.1`, `./ksv upgrade --rollback` |
| Back up | `./ksv backup [--secrets]` |
| Sync the chain data again (keys and slashing protection kept) | `./ksv resync [el\|all]` |
| Voluntary exit (final) | `./ksv exit` |
| Raw Docker Compose | `./ksv compose ps`, `./ksv compose top` |

`KSV_YES=1` answers yes to confirmations (scripts, automation).

## 4. What is where

```
validator-deployment/
├── ksv                    the command: ./ksv help
├── Dockerfile             kit image = official node image + Foundry cast (pinned)
├── compose.yml            el, cl, vc (+ netns in bridge mode); hardened; health checks
├── versions.env           versions pinned by this package release
├── .env.example           every setting, documented      (.env: yours, git-ignored)
├── scripts/               install, configure, keys, register, start, stop, restart,
│                          status, logs, check, upgrade, backup, resync, exit
├── coordinator/           for the network coordinator: make-bundle.sh, add-peer.sh
├── config/                sample firewall, TLS proxy, extra peers
├── docs/                  guides (below)
└── tests/                 static.sh, e2e-local.sh

created by you (all git-ignored):
├── secrets/   0700        node keys, Engine API secret, operator keystore, validator wallet
├── data/                  chain data and the slashing-protection database
├── network/               the imported, verified network bundle
├── state/                 runtime settings, peer table, your public peer entry, deposit data
└── backups/   0700        slashing-protection exports, encrypted secrets
```

## 5. Security in short

* **Private keys never leave your server and never enter the repository.** They are generated locally by
  the official tools in a container without network, written with mode 0600 into `secrets/` (0700), and
  every folder that can hold them is git-ignored. `./ksv check` and `tests/static.sh` verify this.
* Each container gets only the keys it needs, read-only. They are copied to memory at start and the
  processes run as an unprivileged user with no capabilities on a read-only filesystem. The mnemonic is
  never mounted.
* JSON-RPC, beacon API, gRPC and Engine API listen on 127.0.0.1 only. Only the two P2P ports are
  reachable, and peers must prove their post-quantum identity.
* Everything downloaded is verified: image digest or SHA-256, source release SHA-256, bundle SHA-256 and
  `SHA256SUMS`, `ksr-check`, and the genesis hash computed from the genesis file.
* Slashing protection: one key, one validator client; `./ksv backup` exports the slashing-protection
  history and `./ksv resync` keeps it.

Full model and checklist: [docs/SECURITY.md](docs/SECURITY.md).

## 6. Documentation

| Document | For |
|---|---|
| [docs/ONBOARDING.md](docs/ONBOARDING.md) | The complete onboarding process, operator and coordinator side by side |
| [docs/HARDWARE.md](docs/HARDWARE.md) | Hardware, operating system, network and time requirements |
| [docs/CONFIGURATION.md](docs/CONFIGURATION.md) | Every setting: network ID, genesis, bootstrap nodes and peers, ports, addresses |
| [docs/REGISTRATION.md](docs/REGISTRATION.md) | How validator registration works in Ksarovar's proof of stake, step by step |
| [docs/OPERATIONS.md](docs/OPERATIONS.md) | Start, stop, restart, logs, monitoring, backups, moving a validator, exits |
| [docs/UPGRADES.md](docs/UPGRADES.md) | Upgrading the node release and this package; rollback |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model, key handling, offline key generation, hardening checklist |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | How the package uses the official image and tools; design decisions |
| [docs/COORDINATOR.md](docs/COORDINATOR.md) | For the network coordinator: publish the bundle, admit a new node |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Symptoms and fixes |
| [docs/TESTING.md](docs/TESTING.md) | What was tested and how to run the tests |
