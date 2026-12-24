# Upgrades

Two things are versioned separately:

| What | Version | Where | Changed by |
|---|---|---|---|
| Ksarovar node software (execution client, beacon node, validator client, official scripts) | e.g. `0.2.0` | `KSR_NODE_VERSION` in `.env` | `./ksv upgrade VERSION` |
| This package (scripts, compose, docs) | `KSV_VERSION` in `versions.env` | your checkout | `git pull` / new release tarball |

## Upgrading the node release

When the network announces a release (with its image digest, tarball SHA-256 or source SHA-256):

1. **Read the release notes.** A release may:
   * be optional (bug fixes): upgrade at a quiet moment;
   * be **required by an epoch** (a protocol fork): upgrade before that epoch or your node follows the
     old rules and leaves the network;
   * change a database format so that going back is impossible after the first start.
2. Set the new image checksum or digest in `.env` (`KSR_NODE_IMAGE_DIGEST`, `KSR_NODE_IMAGE_TARBALL_SHA256`
   or `KSR_CORE_SOURCE_SHA256`), then:

```bash
./ksv upgrade 0.2.1
```

What it does:

1. gets and verifies the new official image and builds its kit image **while the node keeps running**;
2. exports the slashing protection and backs up `.env` and `state/` (`./ksv backup`);
3. stops the node gracefully (vc → cl → el);
4. sets `KSR_NODE_VERSION=0.2.1` in `.env` and records the step in `state/upgrade-history`;
5. starts the node on the new image and waits for the health checks;
6. checks that the execution client reports the new release.

Downtime is about the time of a restart (20–60 s on a small chain): your validators miss at most one
or two attestations. Then watch `./ksv status` and `./ksv logs` for a few epochs.

## Rolling back

```bash
./ksv upgrade --rollback
```

goes back to the version before the last upgrade, using the previous image (still on the host). Only
roll back if the release notes allow it (no database migration, no fork already passed).

## Upgrading this package

```bash
./ksv backup
git pull                 # or unpack the new release next to the old one and copy .env, secrets/, data/, state/, network/
./ksv install            # verifies the image again and rebuilds the kit image for the new package version
./ksv configure
./ksv restart
```

Your `.env`, `secrets/`, `data/`, `state/`, `network/` and `backups/` are git-ignored and survive
`git pull`. Read the package's release notes for new settings (compare `.env` with `.env.example`).

## Tested

Upgrade and rollback were tested on a running validator node: 0.2.0 → 0.2.0-r2 → 0.2.0 (same binaries
under a new tag, to test the mechanics). Each step stopped cleanly, kept the chain data and the
slashing-protection database, and the node rejoined with peers on both layers (docs/TESTING.md).
