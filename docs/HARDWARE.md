# Hardware and host requirements

A Ksarovar validator node runs three processes: an execution client (`ksarovar`, based on
go-ethereum 1.17), a beacon node (`ksarovar-beacon`, based on Prysm 7.3) and a validator client
(`ksarovar-validator`). This page says what they need and why.

## Summary

| Resource | Minimum | Recommended | Why |
|---|---|---|---|
| CPU | 4 cores (x86-64 or ARM64) | 4–8 modern cores | Block execution, ML-DSA-44 signature checks of every transaction and attestation, PeerDAS column work (Ksarovar nodes are supernodes by default) |
| Memory | 8 GB | 16 GB | Execution client cache + beacon state; Compose limits per process: EL 6 GB, CL 6 GB, VC 1 GB (`KSR_*_MEMORY`) |
| Disk | 100 GB SSD | 250 GB NVMe SSD | Chain state and history grow with use; HDDs are too slow for the state database |
| Network | 10 Mbit/s, stable | 100 Mbit/s, unmetered | Blocks, attestations, blob columns; latency matters more than bandwidth |
| IP address | fixed IPv4, reachable by the network's nodes | dedicated server/VPS IP or a site-to-site VPN | Ksarovar has no public discovery: peers are listed by address |
| Time | NTP-synchronised | chrony / systemd-timesyncd, monitored | Proof of stake works in 12-second slots; a validator with a wrong clock misses its duties |
| Uptime | | 99%+, UPS | A validator loses a little stake for every epoch it is offline |

The core project's production guide uses the same baseline (4 cores, 16 GB RAM, 100 GB SSD to start,
Ubuntu 24.04 LTS). On a young network the usage is much lower than this: the end-to-end test of this
package measured about 50 MB (execution), 400 MB (beacon) and 10–60 MB (validator client) of memory
and under 100 MB of data after joining a network a few hundred slots old (docs/TESTING.md). Size for
growth, not for day one: watch disk use with `./ksv status` and your monitoring.

## Operating system

* **Linux**, 64-bit: Ubuntu 24.04 LTS or 22.04 LTS, Debian 12, or another current distribution with
  systemd. Production uses host networking, which only behaves as intended on Linux.
* macOS and Windows (Docker Desktop) work for **tests only** (bridge mode, docs/TESTING.md).
* Keep the system updated (unattended-upgrades for security fixes) and reboot at quiet times; the
  node comes back by itself (`restart: unless-stopped`, Docker enabled at boot).

## Software

| Package | Version | Install (Ubuntu) |
|---|---|---|
| Docker Engine | 24 or newer | <https://docs.docker.com/engine/install/ubuntu/> (Docker's apt repository) |
| Docker Compose plugin | 2.24 or newer | `docker-compose-plugin` from the same repository |
| python3 | 3.9 or newer | preinstalled on Ubuntu |
| openssl, curl, tar | any | preinstalled |

```bash
sudo usermod -aG docker "$USER"     # then log out and in again
sudo systemctl enable --now docker  # start the node again after a reboot
timedatectl                          # "System clock synchronized: yes"
```

`./ksv install` checks all of this and warns about anything below the minimum.

## Network

Open **only** these ports, and **only** to the network's nodes (their IPs are in the peer table):

| Port | Protocol | What |
|---|---|---|
| 30303 | TCP | execution layer devp2p (hybrid ML-KEM-768 key exchange, ML-DSA-44 node identity) |
| 13100 | UDP | beacon node libp2p over QUIC (TLS 1.3 with X25519MLKEM768, ML-DSA-44 peer ID) |

Not needed: 30303/udp (no discovery), 13000/tcp and 12000/udp (classical transports are off).
**Never** expose 8545 (JSON-RPC), 8551 (Engine API), 3500 (beacon API), 4000 (validator gRPC) or the
metrics ports. They listen on 127.0.0.1 only. Example firewall: `config/firewall-ufw.example.sh`.

Behind NAT, forward both ports to the server and set `P2P_HOST` to the public address. The network's
nodes restrict execution-layer peers to known addresses (`NETRESTRICT`): give the coordinator the
address your connections come **from**.

## Several validators

One node runs any number of validator keys. Add keys rather than nodes. Running more nodes adds
resilience for the network, not rewards. Never run the same keys on two nodes at once (slashing).
