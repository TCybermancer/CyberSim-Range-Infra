#!/usr/bin/env bash
set -euo pipefail

# Remove range telemetry while preserving Wazuh security/dashboard indices,
# installed rules, certificates, and the public bootstrap administrator.
curl -fsSk -u 'admin:CyberSim-Wazuh-ChangeMe1-' \
  -X DELETE 'https://127.0.0.1:9200/wazuh-alerts-*,wazuh-archives-*,wazuh-monitoring-*,wazuh-statistics-*,wazuh-states-*' \
  >/dev/null || true

systemctl stop snort wazuh-dashboard filebeat wazuh-manager wazuh-indexer

find /var/ossec/logs/alerts -type f -exec truncate -s 0 {} + 2>/dev/null || true
find /var/ossec/logs/archives -type f -exec truncate -s 0 {} + 2>/dev/null || true
find /var/ossec/logs/firewall -type f -exec truncate -s 0 {} + 2>/dev/null || true
find /var/log/snort -type f -delete 2>/dev/null || true
find /var/lib/rsyslog -mindepth 1 -delete 2>/dev/null || true
rm -rf /usr/local/src/snort-build/snort3-*/build
sync
