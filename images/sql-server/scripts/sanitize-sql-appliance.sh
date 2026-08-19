#!/usr/bin/env bash
set -euo pipefail

systemctl stop mssql-server

# Preserve the synthetic ACME database and SQL logins, but remove operational
# evidence generated while building and validating the reference appliance.
find /var/opt/mssql/log -type f -exec truncate -s 0 {} \;
find /var/opt/mssql/.system/system/telemetry/log -type f -exec truncate -s 0 {} \; 2>/dev/null || true
find /var/opt/mssql/log -type f \( -name '*.xel' -o -name '*.trc' -o -name '*.mdmp' \) -delete
find /var/opt/mssql/data -maxdepth 1 -type f -name '*.bak' -delete
sync
