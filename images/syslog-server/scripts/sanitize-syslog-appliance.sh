#!/usr/bin/env bash
set -euo pipefail

systemctl stop rsyslog

# Preserve the mounted log volume and its SELinux policy, but remove every
# event and disk-assisted forwarding queue from the reference deployment.
find /var/log/remote -mindepth 1 -delete
find /var/lib/rsyslog -mindepth 1 -delete 2>/dev/null || true
sync
