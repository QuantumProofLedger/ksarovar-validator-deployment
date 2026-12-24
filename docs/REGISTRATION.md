# Validator registration

How a new validator joins Ksarovar's proof of stake, and what `./ksv keys validator` and
`./ksv register` do. This package adds no registration logic of its own: both commands run the
core's official scripts (`validator-keys.sh`, `deposit.sh`, `validator-status.sh`) from the node image.

## The consensus protocol in short

Ksarovar's consensus layer is Ethereum's proof of stake (Gasper: LMD-GHOST fork choice + Casper FFG
finality, mainnet preset, Electra and Fulu rules), with **ML-DSA-44 validator signatures** in place of BLS
(the core's post-quantum Phase 3b). Its parameters:

| Parameter | Value |
|---|---|
| Slot / epoch | 12 s / 32 slots (6.4 min) |
| Stake per validator | 32 KSR (`MIN_ACTIVATION_BALANCE`) |
| Validator key | ML-DSA-44, 1312-byte public key |
| Deposit contract | `0x00000000219ab540356cBB839Cbe05303d7705Fa` (Ksarovar's ML-DSA-44 deposit contract) |
| Deposit processing | EIP-6110: the beacon chain reads deposits from execution blocks (no eth1 voting delay) |
| Fork version of deposit data | `0x100022c1` (`GENESIS_FORK_VERSION`) |
| Withdrawal credentials | `0x01` + 20-byte withdrawal address |
| Activation churn | 128 KSR of new stake per epoch at the current total stake (4 validators per epoch) |
| Exit possible after | 256 epochs of activity (`SHARD_COMMITTEE_PERIOD`, about 27 hours) |
| Finality | needs more than 2/3 of the stake online |

Registration is **permissionless** once your node is part of the network: anyone who sends a valid
32 KSR deposit gets a validator. The deposit contract recomputes the `deposit_data_root` and reverts if
the deposit data was altered; the beacon chain checks the deposit signature (proof of possession of the
validator key) before it creates the validator.

## Step 1: keys and deposit data

```bash
./ksv keys validator COUNT
```

runs the official `scripts/validator-keys.sh nodeN COUNT WITHDRAWAL_ADDRESS` in a container without
network. It creates:

| File | Content | Share? |
|---|---|---|
| `secrets/validators/nodeN/mnemonic.txt` | 24 words; the keys are derived from them | never; offline backup only |
| `secrets/validators/nodeN/assigned/prysm/` + `wallet-password.txt` | the validator client's wallet | this server only |
| `secrets/validators/nodeN/assigned/keys/`, `secrets/` | EIP-2335 keystores + passwords (for moving keys) | never |
| `state/validators/deposits/nodeN.json` | deposit data: public key, withdrawal credentials, amount, signature, `deposit_data_root`, fork version | public |

## Step 2: run the keys on one node

`./ksv start` starts the validator client with the wallet. Starting it before activation is fine: it
waits. The slashing-protection database (`data/network/nodeN/vc`) records everything the validator signs.

## Step 3: the deposits

```bash
./ksv register [--keystore FILE --password-file FILE] [--rpc URL --beacon URL] [--yes]
```

runs the official `scripts/deposit.sh`. Before it signs anything it checks:

1. the RPC is chain 8897;
2. the deposit contract at the deposit address has the expected code (ML-DSA-44 deposit contract, so
   1312-byte keys are required);
3. every deposit was made for Ksarovar's fork version, is at least 1 KSR and has a 1312-byte key;
4. none of the keys is already a validator (a second deposit would be a top-up, not a new validator);
5. the payer has enough KSR for all deposits plus fees.

It then asks for confirmation and sends one transaction per validator, signed with ML-DSA-44 by
`ksr-wallet` (transaction type `0x10`), and waits for each receipt. The payer is your operator account
(`secrets/operator`) unless you pass another keystore. By default it uses your own node's RPC and
beacon API and refuses to run while your node is still syncing.

> **Known display issue (core `deposit.sh`, node release 0.2.0):** the line "fork version …, N deposit(s),
> total X KSR" and the confirmation prompt print the total with `awk printf "%d"`, which the image's
> `mawk` limits to 2³¹−1 gwei. Any total of 32 KSR or more shows as "total 2 KSR" (seen in the tests
> with 1 and with 2 deposits). Only the display is wrong. The amounts sent (each transaction line shows
> 32 KSR) and the balance check, which uses python, are correct.

## Step 4: activation

`./ksv status` shows the life cycle (official `validator-status.sh`):

| Status | Meaning | Typical wait |
|---|---|---|
| `not seen` | the deposit block is not imported yet, or no deposit was sent | seconds |
| `pending deposit` | the beacon chain has the deposit, waiting for its block to be finalized and for churn | ~2–3 epochs (13–20 min) |
| `pending_initialized` | the validator exists (has an index), waiting to become eligible | ~1–2 epochs |
| `pending_queued` | activation epoch set | ~5 epochs (32 min) |
| `active_ongoing` | active: attests every epoch, proposes blocks, may join sync committees | |

About 1 to 1.5 hours in total while the chain finalizes normally. In the test, the deposits of 18:04 UTC became active at
19:04 (epoch 23), and the deposit of 18:22 at 19:23 (epoch 26).

The validator client checks for activation once per epoch, so it can miss the duties of the first
active epoch: in the test the balance dipped by about 0.0005 KSR, then rose from the next epoch on
(the first validator also proposed two blocks within ten minutes of activation). More stake than the churn limit waits
in the queue. If finality is stalled (more than 1/3 of the stake offline), new validators wait.

## Rewards and penalties

* Rewards for attestations, proposals and sync committee duty are added to the validator balance; with
  0x01 credentials the balance above 32 KSR is swept automatically to the withdrawal address.
* Transaction tips of blocks your validators propose go to `FEE_RECIPIENT` (the base fee is burned).
* Offline: you lose about what you would have earned. During a long finality stall the inactivity
  penalty grows.
* **Slashing**: signing two different blocks for one slot, or contradictory attestations, gets a
  validator slashed (part of the stake lost, forced exit). It happens when the same key runs in two
  places. One key, one validator client, and keep the slashing-protection database when you move keys
  ([OPERATIONS.md](OPERATIONS.md#moving-validators-to-another-server)).

## Adding more validators later

`./ksv keys add SET COUNT`, `./ksv register --set SET`, `./ksv keys import SET`. See
[OPERATIONS.md](OPERATIONS.md#adding-validators).

## Exiting

`./ksv exit` runs the official `ksarovar-prysmctl validator exit`. An exit is final. It is accepted
only after 256 epochs of activity. After the exit epoch and the withdrawal delay (256 epochs), the
stake is paid to the withdrawal address. An exit can also be requested from the withdrawal address
(EIP-7002).
