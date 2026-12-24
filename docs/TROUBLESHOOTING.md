# Troubleshooting

Start with `./ksv check` and `./ksv status`; then `./ksv logs PROCESS --tail 300 --no-follow`.

## Install and configure

| Message | Cause | Fix |
|---|---|---|
| `Created .env from .env.example` and install stops | first run | edit `.env` (node image section), run again |
| `Docker Compose ... is too old` | Compose below 2.24 | install the Docker Compose plugin from Docker's repository |
| `KSR_NODE_IMAGE_DIGEST must be the release's image digest` | pull without a digest | copy the digest from the release notes; tags alone are not trusted |
| `manifest unknown` / `not found` (pull) | wrong digest or repository | compare with the release notes |
| `SHA-256 mismatch` (load, build, bundle) | file corrupted or not the published one | download again; never edit the checksum to match |
| `... EL does not report release ksrX` | the image is another release than `KSR_NODE_VERSION` | get the right image |
| `... is not a complete Ksarovar node image: MISSING ...` | image too old for this package version | use a newer node release, or the package version that matches |
| `bundle contains unsafe paths` | archive with `..` or absolute paths | do not use it; ask the coordinator |
| `bundle content does not match its SHA256SUMS` | a bundle file was altered | download again from the coordinator |
| `network ID mismatch` | bundle for another network, or wrong `KSR_CHAIN_ID` | check both against the network's announcement |
| `genesis verification failed` with ksr-check failures | genesis or config inconsistent (e.g. altered timestamp or extraData) | do not use it; ask the coordinator |
| `genesis hash mismatch` | the bundle's genesis is not the network's | do not use it |
| `a DIFFERENT genesis is already imported` | importing another network over an existing one | if intended: move `network/` and `data/` away, then `--force-new-genesis` |
| `the peer table's nodeN is not this node's identity` | another operator has your node number, or you recreated your keys | ask the coordinator for a free number, or restore `secrets/p2p` |
| `FEE_RECIPIENT must be your address` | not set | set it; the beacon node needs it even without validators |

## Start

| Symptom | Cause | Fix |
|---|---|---|
| `P2P_HOST changed since ./ksv keys p2p` | changed IP | `./ksv keys p2p` (updates the entry), `./ksv configure`, send `state/my-peer.json` to the coordinator |
| `el` restarts, `cl` waits | look at `./ksv logs el`: often a port in use (another node on 30303/8545) | stop the other process or use bridge mode |
| `cl` restarts: `no address for nodeN` / `FEE_RECIPIENT` | configuration from an old version | `./ksv configure` |
| `vc` not started | no wallet (`./ksv keys validator`), or `--no-validator` | as intended for a full node |
| `exit code 137` / OOM in `docker inspect` | memory limit too low | raise `KSR_*_MEMORY` (HARDWARE.md) |

## Peers and sync

| Symptom | Cause | Fix |
|---|---|---|
| execution peers 0 | firewall; the network's nodes do not know your entry yet; wrong `P2P_HOST` | check 30303/tcp inbound and outbound; ask the coordinator whether your entry is live; `./ksv check` |
| beacon peers 0, execution peers > 0 | UDP 13100 blocked (QUIC) | open 13100/udp in the firewall and the provider's security group |
| peers listed but `static out` dials fail | an entry in your table is outdated | get the current bundle, or add the peer via `KSR_EXTRA_PEERS_FILE` |
| beacon stuck at `head slot 0`, log repeats `Skip processing batched blocks error=block is already processed: headSlot=0, blockSlot=0` | the chain has a long run of empty slots after genesis; initial sync from genesis stalls on it (seen in the tests) | set `KSR_CHECKPOINT_SYNC_URL` to a trusted beacon API (the coordinator's checkpoint endpoint), `./ksv configure`, `./ksv resync`, `./ksv start` |
| `missing trie node`, EL stuck after a power cut | execution state not written to disk | `./ksv resync el` |
| clock warnings, missed attestations | clock not synchronised | enable NTP: `timedatectl set-ntp true` |

## Validators

| Symptom | Cause | Fix |
|---|---|---|
| `register`: `the beacon node is still syncing` / `the execution client is still syncing` | the node is behind | wait until `./ksv status` shows synced, or pass `--rpc/--beacon` of a trusted synced node |
| `register`: `... already has a validator; a deposit would be a top-up` | the deposit was sent before | nothing to do; a second deposit would only top up |
| `register`: `payer ... has X KSR, needs about Y` | operator account short of KSR | fund it (32 KSR per validator + fees) |
| deposit summary says `total 2 KSR` | display bug of the core's `deposit.sh` 0.2.0 | harmless; check the per-transaction lines (REGISTRATION.md) |
| stays `pending deposit` | the deposit's block is not finalized yet; or the network does not finalize | wait (13–20 min); check finality in `./ksv status` |
| stays `pending_queued` long | activation queue (churn limit) | wait; the status shows the activation epoch |
| `active` but balance falls | validator client down, beacon not synced, wrong clock, or the same key also running elsewhere (danger) | `./ksv status`, `./ksv logs vc`; if the key may run elsewhere stop **this** client at once |
| `vc` log `slashable` / `refusing to sign` | the slashing protection stopped a double vote | do not delete the DB: find the second instance of the key |
| `exit`: `validator has not been active long enough` | 256-epoch minimum | wait about 27 h after activation |

## Recovering

| Situation | Steps |
|---|---|
| server lost, mnemonic and backups available | new server, steps 1–7 of the README with the **same node number** and a new identity, tell the coordinator; restore `secrets/validators/` from the encrypted backup; `./ksv backup import-slashing FILE`; wait 2 epochs; `./ksv start` |
| only the mnemonic | as above, then recreate the keystores with the official `ksarovar-valkeys` from the mnemonic (same key indexes) and import them; without the slashing DB wait at least 2 epochs before starting |
| configuration broken | `./ksv backup` has `.env` and `state/`; `./ksv configure` rewrites `state/` from `.env` and the bundle |
