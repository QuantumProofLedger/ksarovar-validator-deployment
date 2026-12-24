# For the network coordinator

The coordinator runs the network's first nodes (built from the core repository) and publishes what new
operators need. Two tools in `coordinator/` help; neither changes the chain.

## 1. Publish a release of the node software

From the core repository, at a tagged release:

```bash
cd deploy/docker && ./ksarovar-docker.sh build              # ksarovar-node:<version>
```

Publish it in one or more of the forms operators can install from, with the checksum:

| Operators set | You publish |
|---|---|
| `KSR_NODE_IMAGE_SOURCE=pull` | `docker push <registry>/ksarovar-node:<version>`, then the digest: `docker inspect --format '{{index .RepoDigests 0}}' <registry>/ksarovar-node:<version>` |
| `load` | `docker save ksarovar-node:<version> -o ksarovar-node-<version>.tar`, `shasum -a 256` of it |
| `build` | the core's `scripts/package.sh source` tarball and its SHA-256 (built with the release's own Dockerfile) |

Publish the digest or checksums on a channel operators trust (signed release notes, website over
HTTPS), separately from the files.

## 2. Publish the network bundle

```bash
coordinator/make-bundle.sh --core /path/to/QuantumProofLedger-Core [--peers p2p.json] [--out ksarovar-network.tar.gz]
```

It runs the core's own `scripts/package.sh network`, which collects the network's public configuration
(`values.env`, execution genesis, consensus `config.yaml`, genesis state, genesis info, the peer table),
then:

* replaces the peer table with `--peers` if given (e.g. the production server table instead of a
  test one);
* removes the core tarball that `package.sh` adds, and OS junk files;
* refuses to publish if any file looks like a secret (private keys, mnemonics, keystores, passwords);
* writes `NETWORK.txt` (chain ID, genesis hash, genesis time, peers) and `SHA256SUMS`;
* prints the bundle's SHA-256.

Publish the bundle with its **SHA-256, chain ID and genesis hash** (operators put them in `.env`). The
genesis never changes for the life of the network. When the peer table changes, publish a new bundle.

## 2b. Offer a checkpoint sync endpoint (recommended)

A new beacon node syncs from genesis by asking its peers for blocks in ranges of 64 slots. On a network
that ran for a long time without blocks (e.g. it started well after its genesis time), that initial sync
can stall at slot 0: in the tests a fresh node joining the development network, which had about 220
empty slots after genesis, stayed at slot 0 for 15 minutes. With a checkpoint it was synced in about a
minute.

Publish the beacon API of one of your nodes for this, read-only and behind TLS (e.g.
`https://checkpoint.example.org`), and give operators the URL with the bundle (`KSR_CHECKPOINT_SYNC_URL`).
It must serve `/eth/v2/debug/beacon/states/finalized` and `/eth/v2/beacon/blocks/finalized`; Ksarovar's
beacon node does by default. Expose only those paths (see `config/nginx-rpc.example.conf` for a proxy
pattern).

## 3. Onboard an operator

1. Give the operator a **node number** that is not in use (the next free `nodeN`).
2. They run `./ksv keys init` and send you `state/my-peer.json`, their public entry:

   ```json
   { "node5": { "enode": "enode://<id>@<their IP>:30303?pqid=<ML-DSA-44 id>",
                "cl_multiaddr_pq": "/ip4/<their IP>/udp/13100/quic-v1/p2p/<peer id>" } }
   ```

   It contains no secret. Check that the IP is the one they told you, over a second channel.
3. Add it to the peer table your nodes use:

   ```bash
   coordinator/add-peer.sh /path/to/core/deploy/docker/generated/p2p.json state-my-peer.json
   ```

   It validates the entry, refuses a node name that another identity holds and an identity that is
   already listed under another name (unless `--replace`), and keeps a `.bak`.
4. Make your nodes use the new table. With the core's Docker deployment, the table is mounted
   read-only, so restarting one node at a time is enough (`./ksarovar-docker.sh restart 4`, then 3, ...).
   On native servers copy the table to each server's `configs/p2p.json` and restart its node. Your
   nodes then dial the new one; the new one dials them.
5. Publish a new bundle with the new table so later operators know every node
   (`make-bundle.sh --peers ...`). Operators who joined earlier can add the newcomer without a new
   bundle via `KSR_EXTRA_PEERS_FILE`.

Allow inbound P2P from the new address in your firewalls (30303/tcp, 13100/udp).

## 4. Fund operators (test networks)

On a test network, send the operator account 32 KSR per validator plus fees. On a production network
operators bring their own KSR.

## 5. Remove an operator

Delete the entry from the peer table (restore it from the `.bak` or edit it), restart your nodes one
at a time and publish a new bundle. Their validators stay validators until they exit; removing the
peer only stops your nodes from dialing theirs.

## Tested

`make-bundle.sh` was run on the core's Docker network: the bundle passed every check of
`./ksv configure` on a new operator's side. `add-peer.sh` added node 5; the core's node 4 then dialled
it as a pinned static peer and all nodes reported it. See TESTING.md.
