# Testing

## Test suites

| Suite | What | Needs | Run |
|---|---|---|---|
| `tests/static.sh` | syntax of every script; Compose valid in host, bridge and validator modes; container hardening (read-only, no-new-privileges, capabilities, log rotation, restart policy, health checks, localhost-only APIs); no secret-looking file, no key material, no unexplained 32-byte hex value in the package (each scan proves itself on a planted sample); `.gitignore` really keeps secrets out of git; `.dockerignore` | bash, python3, Docker Compose | `tests/static.sh` |
| `tests/e2e-local.sh` | the whole operator journey against a **local** Ksarovar network (the core's Docker network): coordinator bundle → fresh copy of this repository → install → operator account → configure → keys → start → sync, peers, same block hashes as a genesis node → funding (dev account) → validator keys → register → deposits seen by the beacon chain → restart keeps data → backup → `check` → [activation, balance grows] → clean up | the core checkout with its Docker network running (`deploy/docker/ksarovar-docker.sh up`) | `tests/e2e-local.sh --core ../QuantumProofLedger-Core --work /tmp/ksv-e2e` |

Nothing in the tests touches a real network: `e2e-local.sh` checks that the network it talks to is the
local Docker network and funds the test operator from the local development account.

## Results (2026-12-23, node release 0.2.0, package 1.0.0)

Test host: macOS, Docker Desktop 29.3.1 (arm64, Linux VM with 4 GB of memory), Compose 5.1.1. Network
under test: the core's Docker deployment, 4 nodes with 64 genesis validators. The external node (node 5)
ran from a separate copy of this repository in bridge mode, as an outside operator would; memory limits
1 GB / 1.5 GB / 512 MB to fit the test VM.

### Static

`tests/static.sh`: **52 passed, 0 failed**.

### Operator journey, by hand (node 5)

| Step | Result |
|---|---|
| `install` first run | creates `.env` and stops |
| `install --source local` | binaries report `ksr0.2.0`; kit image built with `cast` 1.10.1 (SHA-256 pinned) |
| `install --source load` | tarball SHA-256 verified, image loaded; wrong SHA-256 refused |
| `install --source pull` (local registry) | pulled by digest; no digest refused; wrong digest refused (`manifest unknown`) |
| `install --source build` (official source release) | wrong SHA-256 refused; source archive with `../` and absolute paths refused, nothing extracted; correct release built with its own Dockerfile into **the same image ID** as the official image |
| image of the wrong release (label 0.3.0) / image without `ksarovar-validator` | refused |
| `keys operator` | ML-DSA-44 account, keystore + password 0600 in 0700 |
| `configure` | bundle SHA-256, `SHA256SUMS` (14 files), network ID in 3 files, `ksr-check` 25/25, genesis hash computed by the execution client = announced; 4 peers; `NETRESTRICT` = the 4 peer addresses |
| `configure` with wrong genesis hash, wrong network ID, wrong bundle SHA-256 | refused, nothing installed |
| tampered bundles | changed `genesis.json` → `SHA256SUMS` mismatch; changed genesis time with fresh checksums → `ksr-check` 5 failures; changed extraData with fresh checksums → `ksr-check` 2 failures (genesis hash); archive with unsafe paths → refused. Nothing installed in any case |
| `keys init` | node identity (EL enode with `pqid`, CL QUIC peer ID), Engine API secret; re-running keeps the identity (identical entry) |
| coordinator `add-peer.sh` | added node 5; refused a taken name, a duplicate identity, an entry without `pqid` |
| `start` | el, cl healthy; 4 execution peers; beacon synced from genesis; block hashes equal to genesis node 1 (e.g. block 350 `0x30ed0bbd…99e884d0` on both) |
| coordinator side | after a restart, core node 4 dials node 5 as a pinned static peer |
| `keys validator 2` | 2 keys, 1312-byte ML-DSA-44, 32 KSR, fork `0x100022c1`, 0x01 credentials |
| `register` | official `deposit.sh`: deposits in blocks 207 and 208; status `pending deposit` → `pending_initialized` (indexes 64, 65) → `pending_queued` (activation epoch 23) |
| `keys add batch2 1`, `register --set batch2`, `keys import batch2` | second set with its own mnemonic, deposit in block 297, imported into the running wallet (validator client restarted, 3 keys loaded); second import refused; `status` and `keys list` show both sets |
| `stop` / `start` | clean stops (exit 0 / 143), restart in 20 s, resumed from the last block |
| `backup` | EIP-3076 slashing-protection export (validators, genesis validators root); `--secrets` archive decrypts, contains no mnemonic |
| `upgrade 0.2.0-r2`, `upgrade --rollback` | backup, clean stop, version switched, history recorded, peers back on both layers. Found and fixed: the version edit made `check` ask for a `configure` |
| `resync el` | execution data re-synced from peers in about a minute; `validator.db` kept |
| `configure` on a running node | **bug found and fixed**: it replaced `network/`, so the running containers' bind mounts pointed at deleted files and the health checks failed (`/ksr/values.env: No such file or directory`) while the node itself kept running. Now the files are updated in place (same inodes; the mounted file stayed readable in the container), and `configure` says when a change needs `./ksv restart` |
| `keys remove-mnemonic` | wrong confirmation deletes nothing; one set or all sets deleted (overwritten first) |
| `check` | all checks passed |

### Activation and duties (node 5)

| Check | Result |
|---|---|
| activation | validators 64, 65 `active_ongoing` at epoch 23 (19:04 UTC, deposits about 18:04); validator 66 at epoch 26 (19:23, deposit 18:22) |
| first epoch | the validator client checks for activation once per epoch, so epoch 23's duties were missed: balance −0.0005 KSR, recovered in the next epoch |
| attestations | submitted from epoch 24 on (e.g. slot 781 by 64, slot 796 by 65), with aggregates |
| block proposals | node 5's validators proposed blocks 520, 531 (validator 64) and one more by 65 (slot 837) within half an hour; on genesis node 1 both 520 and 531 are canonical with node 5's fee recipient |
| rewards | balances above 32 KSR swept to the withdrawal address: withdrawals in blocks 523, 562, 563, 581 (0.0003–0.0010 KSR each) |
| `backup` while active | EIP-3076 v5 export with 3 keys, 3 signed blocks and the attestations; validator client stopped and started again |
| `exit` | the official prysmctl ran against the wallet and the beacon node; the beacon node refused: `validator has not been active long enough to exit: 2 of 256 epochs. Validator will be eligible for exit at epoch 279`; `./ksv exit` exits 1 with that reason. **Two bugs found and fixed**: the script passed `--chain-config-file`, which prysmctl does not have; and prysmctl exits 0 when every exit is refused, so `./ksv exit` now asks the beacon chain. An accepted exit was not tested (it needs 256 epochs, about 27 hours) |

### End to end (`tests/e2e-local.sh`, node 6, 1 validator)

**25 passed, 0 failed**, run from this repository against the core's Docker network:

```text
tests/e2e-local.sh --core ../QuantumProofLedger-Core-main --node 6 --validators 1 \
    --checkpoint http://172.31.88.11:3600 --work <temp folder>
```

What the runs found:

1. The first run failed at `configure`: a change made the same day (the restart hint) broke `configure` on
   a **fresh** node, where the files it compares do not exist yet. Fixed, and the test passed that step.
2. The second run failed at "beacon node synced": the fresh beacon node stayed at slot 0 for 15 minutes,
   repeating `Skip processing batched blocks error=block is already processed: headSlot=0, blockSlot=0`.
   The development network had about 220 empty slots after its genesis time (it was started 45 minutes
   late), and initial sync from genesis stalled on them; with debug logging, its range requests for the
   empty ranges came back empty and its peers' scores dropped to zero. Node 5 had passed the same
   point earlier in the day after one such warning. This is in the consensus client's sync, not in this
   package.
3. With checkpoint sync (`KSR_CHECKPOINT_SYNC_URL`, a new `--checkpoint` option of the test) the node
   was synced in about a minute and the whole run passed. For the test, genesis node 1's beacon API was
   made reachable on the Docker network by a temporary forwarding container (removed afterwards);
   COORDINATOR.md now recommends publishing a checkpoint endpoint.

The node 6 validator was registered and seen by the beacon chain; the test node was then stopped and
removed, so that validator is offline on the development network.

## Findings in the core (not changed by this package)

* `scripts/deposit.sh` prints the batch total with `awk printf "%d"`; under the image's `mawk` every
  total of 32 KSR or more shows as "total 2 KSR". Display only; amounts sent are right.
* A brand-new node may stay at slot 0 when the chain had a long stretch of empty slots before its first
  finality; a node joining a finalizing chain syncs normally (node 5 did).
