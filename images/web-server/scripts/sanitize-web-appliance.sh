#!/usr/bin/env bash
set -euo pipefail

systemctl stop httpd

# Keep the application intact while removing activity produced by the reference
# deployment and any transient PHP state.
find /var/log/httpd -type f -exec truncate -s 0 {} \;
find /var/lib/php/session -mindepth 1 -delete 2>/dev/null || true
find /var/cache/httpd -mindepth 1 -delete 2>/dev/null || true
sync
