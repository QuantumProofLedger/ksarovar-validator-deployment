#!/usr/bin/env bash
# ./ksv exit [prysmctl options, e.g. --public-keys 0xKEY1,0xKEY2 | --exit-all] [--force-exit]
#
# Voluntary exit of this node's validators with the official ksarovar-prysmctl. An exit
# is FINAL: the validators stop for good and, after the exit and withdrawal delays, the
# stake returns to the withdrawal address. Keep the node and validator client running
# until `./ksv status` shows the validators as exited.
#
# Consensus rules (mainnet preset): a validator can exit only after it has been active for
# SHARD_COMMITTEE_PERIOD epochs (256 epochs, about 27 hours); the beacon node rejects
# earlier exits. prysmctl asks which keys to exit and for a confirmation phrase.
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured; need_kit
N="$KSR_NODE"
has_wallet || die "no validator wallet for node $N on this machine"
running cl || die "the beacon node is not running: ./ksv start"
echo "  ${R}A voluntary exit cannot be undone.${NC}"
confirm "Continue to the official exit tool for node $N's validators?" || die "cancelled"
tool --net node --tty -- \
  "HOME=/opt/ksarovar/.toolchain/home ksarovar-prysmctl validator exit \
     --wallet-dir /profile/secrets/validators/node$N/assigned/prysm \
     --wallet-password-file /profile/secrets/validators/node$N/wallet-password.txt \
     --beacon-rpc-provider 127.0.0.1:4000 --accept-terms-of-use $*"
# (prysmctl takes the fork and genesis data for the exit signature from the beacon node; it has no
# --chain-config-file option. Same command as the core's docs/OPERATIONS.md.)

# prysmctl exits 0 even when the beacon node refused every exit: ask the beacon chain.
step "Exit status (official scripts/validator-status.sh)"
st="$(tool --net node -- "/opt/ksarovar/scripts/validator-status.sh /profile/validators/deposits/node$N.json --beacon http://127.0.0.1:3500" 2>&1 || true)"
echo "$st" | sed -n '/pubkey/,$p' | sed 's/^/    /'
if echo "$st" | grep -Eq 'active_exiting|exited_|withdrawal_'; then
  ok "exit accepted: keep the node running until the validators show exited (docs/OPERATIONS.md)"
else
  die "no exit was accepted (see the beacon node's reason above; an exit needs 256 epochs of activity)"
fi
