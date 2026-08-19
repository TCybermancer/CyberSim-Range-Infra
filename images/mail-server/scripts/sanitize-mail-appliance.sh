#!/usr/bin/env bash
set -euo pipefail

systemctl stop httpd postfix dovecot
postsuper -d ALL >/dev/null 2>&1 || true

# Remove messages and Dovecot indexes while preserving every provisioned
# mailbox and its ownership.
find /home -mindepth 2 -maxdepth 2 -type d -name Maildir -print0 |
  while IFS= read -r -d '' maildir; do
    owner=$(stat -c '%U' "$maildir")
    group=$(stat -c '%G' "$maildir")
    find "$maildir" -mindepth 1 -delete
    install -d -m 0700 -o "$owner" -g "$group" \
      "$maildir/cur" "$maildir/new" "$maildir/tmp"
  done

# Remove Roundcube sessions, identities, and address-book content by
# recreating its local database from the packaged clean schema.
rm -f /var/lib/roundcubemail/roundcube.db
sqlite3 /var/lib/roundcubemail/roundcube.db \
  < /usr/share/roundcubemail/SQL/sqlite.initial.sql
chown apache:apache /var/lib/roundcubemail/roundcube.db
chmod 0660 /var/lib/roundcubemail/roundcube.db

find /var/lib/php/session -mindepth 1 -delete 2>/dev/null || true
find /var/lib/roundcubemail/temp -mindepth 1 -delete 2>/dev/null || true
find /var/log/roundcubemail -type f -exec truncate -s 0 {} + 2>/dev/null || true
sync
