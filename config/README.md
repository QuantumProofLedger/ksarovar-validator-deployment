# Sample configuration files

| File | Use |
|---|---|
| [`../.env.example`](../.env.example) | All settings of a node. `./ksv install` copies it to `.env`. |
| [`extra-peers.example.json`](extra-peers.example.json) | Format of extra peers (`KSR_EXTRA_PEERS_FILE`) and of the peer table. |
| [`firewall-ufw.example.sh`](firewall-ufw.example.sh) | Firewall of a validator server: only the P2P ports, only to the network's nodes. |
| [`nginx-rpc.example.conf`](nginx-rpc.example.conf) | Optional TLS proxy for your node's JSON-RPC. |

Files the **network** gives you (never edit them):

| File | Where it ends up | Verified by |
|---|---|---|
| Network bundle `ksarovar-network-*.tar.gz` | `network/` (`./ksv configure`) | `KSR_NETWORK_BUNDLE_SHA256`, its `SHA256SUMS`, the official `ksr-check`, and the genesis hash computed by `ksarovar` (`KSR_GENESIS_HASH`) |
| Node image (registry tag, tarball or source release) | Docker image `ksarovar-node:<version>` (`./ksv install`) | digest / SHA-256, and the release the binaries report |

Files **you** create (git-ignored, never shared, except the public ones marked):

| File | Created by | Share? |
|---|---|---|
| `secrets/p2p/nodeN/*` | `./ksv keys p2p` | never |
| `state/my-peer.json` | `./ksv keys p2p` | **public**: send it to the coordinator |
| `secrets/jwt/nodeN.hex` | `./ksv keys jwt` | never |
| `secrets/operator/{keystore.json,password.txt}` | `./ksv keys operator` | never (back up offline) |
| `secrets/validators/nodeN/mnemonic.txt` | `./ksv keys validator` | never; offline backup, then `./ksv keys remove-mnemonic` |
| `secrets/validators/nodeN/assigned/`, `wallet-password.txt` | `./ksv keys validator` | never; only this server |
| `state/validators/deposits/nodeN.json` | `./ksv keys validator` | public (deposit data) |
