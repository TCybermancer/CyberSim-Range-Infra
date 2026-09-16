# Monday deployment readiness

Target: Monday, 2026-09-21. This is a repository/history review, not a fresh
live infrastructure certification. Existing validation records are from August.

## Release blockers

- Implement the standalone-ESXi OVA-import path for DC provisioning. The current
  template-clone API path is unsupported on the reference host.
- Upgrade the fresh DC base from PowerShell 3.0 to WMF 5.1 (KB3191565), validate
  Ansible access, and regenerate/reimport the OVA before using modern Windows
  modules for promotion. The existing ACME-DC already received this upgrade.
- Validate a deployment end to end without touching the live ACME-DC forest.
- Complete a live workstation domain-join and puppet-action test.

## Deployment rehearsal

1. Confirm current ESXi inventory, datastore/RAM capacity, all artifact files,
   and checksums. Artifact binaries are ignored by Git; retain them separately.
2. Confirm VLAN 10 users, VLAN 20 services, VLAN 30 security, and VLAN 200 OOB
   port groups, routing, DNS, and firewall policy. Keep management traffic OOB.
3. Deploy DC with Vlan200 DHCP plus Vlan20 static service identity. Do not create
   a conflicting forest/address alongside ACME-DC. Confirm AD/DNS and routing.
4. Deploy SQL, mail, file, and web services on VLAN 20. Run their smoke tests.
5. Deploy LOG-01, WEC-01, and MON-01 on VLAN 30. Confirm WEF -> NXLog TLS ->
   LOG-01 -> Wazuh and Snort -> Wazuh with a fresh test marker; no endpoint agents.
6. Deploy one representative user endpoint on VLAN 10; verify domain join,
   login, puppet actions, mail, shares, intranet/SQL, and collected telemetry.
7. Record deployment inputs, current IPs, public default credentials, rollback
   snapshots, artifact locations, and observed test results. Freeze the release
   after the rehearsal; avoid new features before Monday.

## Fallback

Use the existing validated ACME-DC rather than replace it if fresh-forest
automation is not ready. This fallback still requires a current live smoke-test
pass and an endpoint/action rehearsal; August records alone are not a go/no-go.
