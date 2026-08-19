#!/usr/bin/env bash
set -euo pipefail

systemctl stop smb winbind

# Remove lab content while preserving the share roots and their ACL model.
find /srv/samba/public -mindepth 1 -delete
find /srv/samba/finance -mindepth 1 -delete

# A reusable appliance must not contain the reference host's machine password,
# Kerberos keys, SID mapping databases, or Winbind caches. The AD computer
# account is intentionally left untouched so reverting the reference snapshot
# restores a working live FILE-01.
rm -f /etc/krb5.keytab
rm -f /var/lib/samba/private/secrets.tdb
find /var/lib/samba -maxdepth 2 -type f \
  \( -name '*.tdb' -o -name '*.ldb' -o -name '*.cache' \) -delete
find /var/cache/samba -mindepth 1 -delete 2>/dev/null || true
find /run/samba -mindepth 1 -delete 2>/dev/null || true
sync
