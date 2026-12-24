# Operations

## Starting, stopping, restarting

| Command | What happens |
|---|---|
| `./ksv start` | Pre-start checks (keys present, permissions, `P2P_HOST` matches your peer entry), then execution client → beacon node (when the EL is healthy) → validator client (when the beacon node is healthy, and only if a wallet exists). Waits for the health checks. |
| `./ksv start --no-validator` | Execution client and beacon node only (full node). |
| `./ksv stop` | Graceful stop in reverse order: validator client, beacon node, execution client. SIGTERM, with 1, 3 and 5 minutes before Docker would force it; the execution client writes its state to disk. |
| `./ksv stop vc` | Only the validator client: your validators stop signing, the node keeps following the chain. |
| `./ksv stop --down` | Also removes the containers (data, keys and settings stay). |
| `./ksv restart [vc\|cl\|el]` | Graceful stop + start, of one process or all. |

**Automatic restarts**: every process has `restart: unless-stopped`. Docker restarts a crashed
process at once and starts the node again after a reboot (enable Docker at boot:
`sudo systemctl enable docker`). A node you stopped with `./ksv stop` stays stopped.

**Health checks** (Docker marks a process unhealthy after 4 failures):

| Process | Check | Interval |
|---|---|---|
| el | JSON-RPC `eth_chainId` returns the network ID | 15 s |
| cl | beacon REST `/eth/v1/node/health` is 200 (synced) or 206 (syncing) | 15 s |
| vc | validator client `/healthz` answers | 20 s |

The beacon node starts only after the execution client is healthy, and the validator client only
after the beacon node is.

## Status and logs

```bash
./ksv status            # processes + health + restarts, network ID, block, peers on both layers,
                        # genesis actually in use, head slot, sync distance, finality, versions,
                        # and each validator's status and balance
./ksv logs              # all processes, follow
./ksv logs vc --tail 500 --no-follow
./ksv check             # full health and safety review; exit status 1 on problems
```

Logs use Docker's json-file driver, rotated at 10 × 100 MB per process. The beacon node and validator
client also write `data/network/nodeN/logs/{cl,vc}.log`.

Lines worth knowing:

| Process | Line | Meaning |
|---|---|---|
| vc | `Submitted new attestations` | your validators vote, every epoch |
| vc | `Submitted new block` | one of your validators proposed a block |
| vc | `Waiting for deposit to be observed by beacon node` / `Waiting to be assigned activation epoch` | before activation: normal |
| cl | `Synced new block` | the beacon node follows the chain |
| el | `Imported new potential chain segment` | the execution client imports blocks |

## Monitoring

Prometheus metrics are on 127.0.0.1 inside the node's network: beacon node `:8080/metrics`, validator
client `:8180/metrics`. In host mode, a Prometheus on the same server scrapes them directly. Alert on:

* a process not `healthy` for 5 minutes, or a growing restart count (`./ksv status`);
* beacon `sync distance` > 2 slots for 5 minutes, or peers = 0 on either layer;
* finality not advancing for 4 epochs (justified/finalized in `./ksv status`; this is network-wide);
* a validator balance lower than one epoch earlier (missed duties);
* disk above 80 %, clock unsynchronised (`timedatectl`).

A simple cron alternative: `./ksv check >/dev/null || <send an alert>` every 5 minutes.

## Backups

```bash
./ksv backup              # slashing-protection export (EIP-3076) + .env + state/
./ksv backup --secrets    # + secrets/ encrypted with a passphrase (AES-256, PBKDF2), WITHOUT the mnemonic
KSV_BACKUP_PASSFILE=/root/backup-pass ./ksv backup --secrets     # unattended
```

The validator client is stopped for the few seconds of the slashing-protection export. Copy `backups/`
off the server. The mnemonic is backed up separately, offline, once.

What can be rebuilt and what not:

| Lost | Consequence | Recovery |
|---|---|---|
| chain data (`data/` el, cl) | none | it syncs again: `./ksv resync` |
| slashing-protection database (`data/network/nodeN/vc`) | **risk of slashing** if restarted without it | import the last export (`./ksv backup import-slashing FILE`) **and** wait 2 epochs before starting |
| node identity (`secrets/p2p`) | peers no longer recognise you | `./ksv keys p2p` creates a new one; send the new `state/my-peer.json` to the coordinator |
| validator wallet | the validators stop | restore from the encrypted backup, or recreate from the mnemonic with the official `ksarovar-valkeys` |
| mnemonic **and** wallet | **validators and stake lost** | none: keep the offline backup |

## Re-syncing

```bash
./ksv resync el     # execution data only (e.g. "missing trie node" after a power cut)
./ksv resync        # execution and beacon data
```

The keys and the slashing-protection database are kept. Never delete the whole `data/` folder to fix
a node.

## Adding validators

A node's first set is `nodeN` (`./ksv keys validator COUNT`). More validators go into further sets,
each with its own mnemonic, then into the same wallet:

```bash
./ksv keys add batch2 4         # official validator-keys.sh: secrets/validators/batch2, deposits/batch2.json
#   back up secrets/validators/batch2/mnemonic.txt offline
./ksv register --set batch2     # official deposit.sh for this set (4 × 32 KSR)
./ksv keys import batch2        # official "ksarovar-validator accounts import" into node N's wallet;
                                # stops and restarts the validator client
./ksv status                    # shows the validators of node N and of every set imported into it
```

`keys import` is the same import the core's `scripts/import-validators.sh` performs on native nodes.
It records `secrets/validators/SET/IMPORTED_INTO` and refuses to import a set twice. Never copy a set
to a second node. It is fine to import before or after the deposits: the validator client waits for
activation.

## Moving validators to another server

1. On the old server: `./ksv stop vc` and **keep it stopped** (disable the old server if you can).
2. `./ksv backup --secrets`, and copy the backups to the new server.
3. Wait at least **2 epochs (13 minutes)** after the last signature.
4. On the new server (installed, configured, synced with its own node identity): restore `secrets/validators/`,
   `./ksv backup import-slashing backups/slashing-protection-*.json`, then `./ksv start`.
5. Confirm in `./ksv status` that the validators attest from the new server only.

## Leaving the network

1. `./ksv exit` (final). It asks which validators; `./ksv exit --public-keys 0xKEY` names them,
   `--exit-all` takes all of them, `--force-exit` skips prysmctl's confirmation phrase. Afterwards it asks the
   beacon chain whether the exit was accepted and fails with the beacon node's reason if not (for example
   `has not been active long enough to exit: 2 of 256 epochs`). Keep the node running until `./ksv status` shows `exited_*`, then
   `withdrawal_*`. The stake is paid to the withdrawal address after the withdrawal delay.
2. `./ksv stop --down`.
3. Ask the coordinator to remove your entry from the peer table.
4. Wipe the server's disks if it is reused; keep the mnemonic until the stake has arrived.
