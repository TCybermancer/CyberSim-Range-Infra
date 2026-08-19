#!/usr/bin/env bash
set -euo pipefail

install -m 0750 /dev/stdin /usr/local/sbin/cybersim-sanitize-image <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

# Run immediately before the final powered-off image is exported. This is
# intentionally separate from the Packer provisioning pass: clearing the
# active network profile during Packer would sever its SSH communicator.
hostnamectl set-hostname localhost.localdomain

find /var/log -type f -exec truncate -s 0 {} +
rm -rf /tmp/* /var/tmp/*
rm -f /root/.bash_history /home/*/.bash_history
rm -f /etc/ssh/ssh_host_*
rm -f /var/lib/cybersim/identity-initialized

truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
mkdir -p /var/lib/dbus
ln -s /etc/machine-id /var/lib/dbus/machine-id

# Delete the build-only static address. Deployment customization creates the
# real interface profile before the clone is allowed onto its target VLAN.
nmcli --terse --fields NAME connection show | while IFS= read -r connection; do
  nmcli connection delete "$connection"
done

rm -f /var/lib/NetworkManager/*lease* /var/lib/dhclient/* 2>/dev/null || true
sync
poweroff
SCRIPT

install -m 0644 /dev/stdin /etc/systemd/system/cybersim-firstboot-identity.service <<'UNIT'
[Unit]
Description=Generate unique CyberSim clone identity
DefaultDependencies=no
Before=sshd.service
After=local-fs.target
ConditionPathExists=!/var/lib/cybersim/identity-initialized

[Service]
Type=oneshot
ExecStart=/usr/bin/systemd-machine-id-setup
ExecStart=/usr/bin/ssh-keygen -A
ExecStart=/usr/bin/mkdir -p /var/lib/cybersim
ExecStart=/usr/bin/touch /var/lib/cybersim/identity-initialized

[Install]
WantedBy=multi-user.target
UNIT

systemctl enable cybersim-firstboot-identity.service
