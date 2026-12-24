# Validator onboarding: the complete process

Two parties take part: **you**, the operator of a new validator node, and the **coordinator**, who
runs the network and its peer table. This page lists every step in order, who does it, and what is
exchanged. Only public information is ever exchanged; your private keys never leave your server.

```
 OPERATOR                                              COORDINATOR
 ────────                                              ───────────
 0. ask to join  ─────── server IP, contact ─────────▶ assigns a node number
                 ◀─── node number, node release, ──── publishes the network bundle,
                      image digest / SHA-256,         its SHA-256 and the genesis hash
                      bundle + SHA-256, genesis hash  (coordinator/make-bundle.sh)
 1. install          ./ksv install
 2. operator account ./ksv keys operator
 3. settings         .env
 4. verify network   ./ksv configure
 5. node keys        ./ksv keys init
 6. public entry ──────── state/my-peer.json ───────▶ coordinator/add-peer.sh, allow the IP
                                                      (firewall, NETRESTRICT), distribute
                                                      the peer table, restart nodes one by one
 7. start + sync     ./ksv start, ./ksv status
 8. validator keys   ./ksv keys validator COUNT   (mnemonic → offline backup)
 9. validator client ./ksv start
10. stake            fund the operator account (32 KSR per validator + fees)
11. register         ./ksv register    → deposits on chain (EIP-6110)
12. activation       ./ksv status: pending → active_ongoing  (~1–1.5 h)
13. operate          ./ksv backup, ./ksv check, monitoring, upgrades
```

## 0. Before you start

* Read [HARDWARE.md](HARDWARE.md) and prepare a Linux server with Docker.
* Decide the **withdrawal address**: rewards and, after an exit, the stake go there. It is written into
  the deposit and can never be changed. Use an ML-DSA-44 account you control and have backed up (the
  operator account of step 2, or one from the Ksarovar Wallet).
* Ask the coordinator to join. Give them your server's public (or VPN) IPv4 address. You receive:

| Item | Example | Goes to |
|---|---|---|
| Node number | `5` | `KSR_NODE` |
| Node release | `0.2.0` | `KSR_NODE_VERSION` |
| Image source + checksum | registry + `sha256:…` digest, or tarball + SHA-256, or source release + SHA-256 | `KSR_NODE_IMAGE_*`, `KSR_CORE_SOURCE*` |
| Network bundle | `ksarovar-network-d02a21ed.tar.gz` | `KSR_NETWORK_BUNDLE` |
| Bundle SHA-256 | `5f7736…` | `KSR_NETWORK_BUNDLE_SHA256` |
| Network ID | `8897` | `KSR_CHAIN_ID` |
| Genesis hash | `0xd02a21ed…489140` | `KSR_GENESIS_HASH` |

Get the genesis hash and checksums through a channel you trust (the network's website over HTTPS, a
signed announcement), not only in the same message as the files.

## 1–5. Install, account, settings, verification, node keys

Follow README steps 2–6. In short:

```bash
./ksv install                 # creates .env and stops: edit the image section
nano .env
./ksv install                 # host checks, official image (verified), kit image
./ksv keys operator           # your ML-DSA-44 operator account
nano .env                     # KSR_NODE, P2P_HOST, genesis hash, bundle, FEE_RECIPIENT, ...
./ksv configure               # imports and verifies the network
./ksv keys init               # node identity + Engine API secret, state/my-peer.json
```

What `configure` proves before anything is installed: the bundle matches its published SHA-256 and its
own `SHA256SUMS`; the network ID is the same in your `.env`, the network values, the execution genesis
and the consensus config; the official `ksr-check` finds the execution and consensus genesis consistent;
and the genesis block hash, computed by the official execution client from the genesis file, equals the
announced hash.

## 6. Admission to the peer table

Ksarovar nodes find each other through a fixed **peer table** (`p2p.json`), not public discovery. Each
entry pins a node's post-quantum identity on both layers: the enode's `?pqid=` and the beacon node's
ML-DSA-44 peer ID. A node only accepts a peer that proves the identity listed for it.

* **You** send `state/my-peer.json` (public) to the coordinator.
* **The coordinator** runs `coordinator/add-peer.sh` ([COORDINATOR.md](COORDINATOR.md)), allows your IP
  in their firewall and `NETRESTRICT`, distributes the new table and restarts their nodes one at a
  time. Their nodes then also dial you.

Your node dials the network's nodes and is accepted as soon as your IP is allowed. Admission to the
table makes the connection two-way and survives restarts on both sides.

## 7. Start and sync

```bash
sudo PEERS="<peer IPs>" bash config/firewall-ufw.example.sh   # review it first
./ksv start
./ksv status
```

The beacon node syncs first (minutes on a young network), then the execution client imports the
blocks. Wait for `synced`, `sync distance 0`, a growing block number and peers on both layers.
`./ksv check` runs the full review.

## 8–9. Validator keys and validator client

```bash
./ksv keys validator 2        # confirms the withdrawal address; creates mnemonic, wallet, deposit data
# back up secrets/validators/node5/mnemonic.txt OFFLINE, then:
./ksv keys remove-mnemonic
./ksv start                   # starts the validator client too
```

The keys are ML-DSA-44 validator keys derived from the mnemonic by the official `ksarovar-valkeys`
(key *i* = HMAC-SHA256(BIP-39 seed, "ksarovar/ml-dsa-44/validator/" ‖ *i*)). The deposit data commits to
the public key, the withdrawal credentials (0x01 + your withdrawal address), the amount (32 KSR) and
Ksarovar's fork version, and is signed by the validator key.

## 10–12. Stake, register, activation

See [REGISTRATION.md](REGISTRATION.md) for the protocol behind these steps.

```bash
./ksv register                # official deposit.sh: checks, confirmation, one transaction per validator
./ksv status                  # follow pending deposit → active_ongoing
```

## 13. Operate

* `./ksv backup --secrets` after registration, and copy the backups off the server.
* Monitoring and alerts: [OPERATIONS.md](OPERATIONS.md#monitoring).
* Upgrades when the network announces a release: [UPGRADES.md](UPGRADES.md).
* Leaving: `./ksv exit`, then keep the node running until the validators have exited, then tell the
  coordinator so they can remove your entry ([OPERATIONS.md](OPERATIONS.md#leaving-the-network)).
