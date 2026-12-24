# Security

## What is at stake

| Asset | If stolen | If lost |
|---|---|---|
| Validator mnemonic | attacker can sign as your validators (slashing), and recreate the keys | only way to recreate the keys after losing the server |
| Validator wallet + password | attacker can run your validators elsewhere (double signing = slashing) | restore from backup or mnemonic |
| Withdrawal address key | attacker gets your rewards and stake | rewards and stake unreachable |
| Operator keystore + password | attacker spends its balance | its balance is lost |
| Node identity (P2P keys) | attacker can impersonate your node to peers | create a new one, tell the coordinator |
| Engine API secret | local attacker can steer your execution client | create a new one (`rm` it, `./ksv keys jwt`) |
| Slashing-protection database | | risk of slashing on restart without it |

## How this package protects them

**Generated locally, never in the repository.**
* All keys are created on your machine by the official tools (`ksr-p2pkeys`, `ksarovar-valkeys` via
  `validator-keys.sh`, `ksr-wallet`, `openssl rand`), in a container with **no network**
  (`--network none`), running as you, read-only, without capabilities.
* They are written to `KSR_SECRETS_DIR` (mode 0700) with mode 0600. `secrets/`, `data/`, `state/`,
  `network/`, `backups/`, `.env`, `mnemonic.txt`, `wallet-password.txt`, `*.hex` and node key files are
  git-ignored, and `.dockerignore` keeps the whole repository out of every image build.
* `tests/static.sh` scans the package for keys, seeds and secret-looking files, and proves that git
  would not track them. `./ksv check` verifies permissions and that nothing secret is tracked.
* No key, password or credential is hard-coded anywhere; `.env` holds addresses and settings only.

**Least privilege at run time.**
* Each container mounts only the secrets of its own process, read-only. The execution client and
  beacon node get the node identity and Engine API secret; the validator client gets the wallet and
  its password. **The mnemonic is never mounted.**
* At start the official entrypoint copies them to a tmpfs (memory, mode 0600, owner `ksarovar`), then
  drops to uid 10001 with no capabilities. Root filesystem read-only, `no-new-privileges`, all
  capabilities dropped except the six the start-up step needs (CHOWN, DAC_OVERRIDE, FOWNER,
  SETUID, SETGID, KILL to pass the stop signal on).
* JSON-RPC, Engine API (JWT), beacon API, gRPC and metrics listen on 127.0.0.1. Admin and debug RPC
  are not served over HTTP.

**Verified inputs.**
* Node image: by registry digest, or tarball SHA-256, or source release SHA-256 built with the
  release's own Dockerfile; then the binaries must report the requested release.
* `cast` (Foundry) is pinned by version and SHA-256 (the same digests the core uses).
* Network bundle: SHA-256, `SHA256SUMS`, unsafe archive paths refused, network ID in four places,
  the official `ksr-check`, and the genesis hash computed by the official execution client.

**Network.**
* Post-quantum everywhere: hybrid ML-KEM-768 key exchange and ML-DSA-44 node identity on the execution
  layer; QUIC with TLS 1.3 `X25519MLKEM768` and ML-DSA-44 peer IDs on the beacon layer. A peer must
  prove the identity the peer table lists.
* Execution-layer peers are limited to the peer table's addresses (`NETRESTRICT`).
* Open only 30303/tcp and 13100/udp, only to the network's nodes (`config/firewall-ufw.example.sh`).

## Your checklist

- [ ] Dedicated server; SSH with keys only, no password login; root login disabled; automatic security updates.
- [ ] Firewall: only SSH and the two P2P ports, P2P only from the network's nodes.
- [ ] Disk encryption where the provider allows it (the keys are files on disk).
- [ ] Mnemonic: written down or encrypted offline, in two places, **not on the server**
      (`./ksv keys remove-mnemonic`). Best: generate the keys offline (below).
- [ ] Withdrawal address: a key kept offline, not the hot operator account, if your stake is large.
- [ ] Operator keystore: holds only what deposits need; move the rest away.
- [ ] `./ksv backup --secrets` after every key change; backups stored off the server, passphrase elsewhere.
- [ ] One validator client per key: never start the same wallet on a second server, not even "for a minute".
- [ ] Clock synchronised; monitoring and alerts (OPERATIONS.md).
- [ ] `./ksv check` passes.

## Generating validator keys offline

The safest place for the mnemonic is a computer that never connects to a network.

1. On an **online** machine, prepare the package and the images:
   `./ksv install`, `./ksv configure` (any node number), then
   `docker save ksarovar-validator-kit:<version>-<pkg> -o kit.tar` and copy the repository folder + `kit.tar`
   to a USB stick.
2. On the **offline** machine (Linux with Docker): `docker load -i kit.tar`, then in the package
   folder set `KSR_NODE` and `KSR_WITHDRAWAL_ADDRESS` in `.env` and run
   `./ksv keys validator COUNT`.
3. Write down the mnemonic. Copy to the USB stick **only**:
   `secrets/validators/nodeN/assigned/`, `secrets/validators/nodeN/wallet-password.txt` and
   `state/validators/deposits/nodeN.json`.
4. On the server, put them at the same paths (`chmod -R go-rwx secrets`), then `./ksv start` and
   `./ksv register`.
5. Wipe the USB stick. The offline machine keeps only the mnemonic, or nothing.

## Reporting a vulnerability

Report security problems in this package or in Ksarovar privately to the network's security contact
(see the network's website), not in public issues.

## Known limitations

* Validator keys sit in an encrypted local wallet on the server. A remote signer for ML-DSA-44 keys is
  an open item of the core project.
* The core's own security review lists what must happen before a public launch (audit, economics
  approval, second client). Read it before you stake real value.
