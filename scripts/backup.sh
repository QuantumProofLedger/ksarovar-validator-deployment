#!/usr/bin/env bash
# ./ksv backup [--secrets]
#
# Writes to KSR_BACKUP_DIR (0700):
#   slashing-protection-<time>.json   EIP-3076 history of everything your validators signed
#                                     (official ksarovar-validator export). Needed when you
#                                     move validators to another server. The validator
#                                     client is stopped for the export (a few seconds).
#   config-<time>.tar.gz              .env, state/ (peer table, deposit data, runtime)
#   secrets-<time>.tar.gz.enc         with --secrets: secrets/ WITHOUT the mnemonic,
#                                     encrypted with a passphrase you type (AES-256, PBKDF2;
#                                     KSV_BACKUP_PASSFILE=FILE for unattended backups)
#
#   ./ksv backup import-slashing FILE  import an EIP-3076 file into this node's validator DB
#                                      (before the first start on a new server)
source "$(dirname "$0")/lib.sh"
ksv_load
need_node; need_configured; need_kit
N="$KSR_NODE"; T="$(date -u +%Y%m%dT%H%M%SZ)"
secure_dir "$BACKUPS"

if [[ "${1:-}" == import-slashing ]]; then
  f="$(abspath "${2:?usage: ./ksv backup import-slashing FILE}")"; [[ -f "$f" ]] || die "$f not found"
  running vc && die "stop the validator client first: ./ksv stop vc"
  mkdir -p "$DATA/network/node$N/vc"
  step "Importing slashing protection from $(basename "$f")"
  # The file goes in through stdin: the node user (uid 10001) owns the validator DB but
  # cannot read your files.
  tool --as-node -v "$DATA:/data" -- \
    "set -e; cat > /tmp/slashing.json; ksarovar-validator slashing-protection-history import --accept-terms-of-use \
       --datadir /data/network/node$N/vc --slashing-protection-json-file /tmp/slashing.json >/tmp/import.log 2>&1 \
       || { tail -5 /tmp/import.log; exit 1; }" < "$f" || die "import failed"
  ok "imported"; exit 0
fi

was_running=0
# The data folder belongs to the node user (uid 10001, mode 0700): look as that user.
if tool --as-node -v "$DATA:/data" -- "test -f /data/network/node$N/vc/validator.db" 2>/dev/null; then
  step "Slashing protection (official export)"
  if running vc; then was_running=1; dc stop vc 2>&1 | sed 's/^/    /'; fi
  # Exported as the node user (it owns the validator DB), written by you through stdout.
  (umask 077; tool --as-node -v "$DATA:/data" -- \
    "set -e; d=\$(mktemp -d); ksarovar-validator slashing-protection-history export --accept-terms-of-use \
       --datadir /data/network/node$N/vc --slashing-protection-export-dir \$d >/tmp/export.log 2>&1 \
       || { tail -5 /tmp/export.log >&2; exit 1; }; cat \$d/*.json" > "$BACKUPS/slashing-protection-$T.json") \
    || { rm -f "$BACKUPS/slashing-protection-$T.json"; (( was_running )) && dc up -d vc >/dev/null 2>&1; die "export failed"; }
  (( was_running )) && dc up -d vc 2>&1 | sed 's/^/    /'
  ok "$BACKUPS/slashing-protection-$T.json ($(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d.get("data",[])),"validator(s)")' "$BACKUPS/slashing-protection-$T.json"))"
else
  info "no validator database yet (validator client never ran): no slashing protection to export"
fi

step "Configuration"
tar -czf "$BACKUPS/config-$T.tar.gz" -C "$KSV_ROOT" .env state
ok "$BACKUPS/config-$T.tar.gz"

if [[ "${1:-}" == --secrets ]]; then
  step "Secrets (encrypted, without the mnemonic)"
  command -v openssl >/dev/null || die "openssl is needed on the host for --secrets"
  # Passphrase: typed (default), or KSV_BACKUP_PASSFILE for unattended backups (keep that
  # file somewhere else than the backups, mode 0600).
  PASS=(); [[ -n "${KSV_BACKUP_PASSFILE:-}" ]] && PASS=(-pass "file:$KSV_BACKUP_PASSFILE")
  tar -czf - -C "$(dirname "$SECRETS")" --exclude 'mnemonic.txt' "$(basename "$SECRETS")" \
    | openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt ${PASS[@]+"${PASS[@]}"} -out "$BACKUPS/secrets-$T.tar.gz.enc"
  chmod 600 "$BACKUPS"/*
  ok "$BACKUPS/secrets-$T.tar.gz.enc"
  info "restore: openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in FILE | tar -xzf -"
fi
chmod 600 "$BACKUPS"/* 2>/dev/null || true
info "copy the backups off this server (and keep the mnemonic offline, separately)"
