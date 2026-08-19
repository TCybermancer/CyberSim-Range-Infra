# CyberSim Range Administration Notes

This repository builds an intentionally vulnerable, isolated cyber range. The
credentials below are public deployment defaults, not secrets. Change them
after deployment when the range is shared, routed outside the lab, or retained
for anything other than repeatable testing.

## Public lab defaults

| Purpose | Username | Default password |
| --- | --- | --- |
| Windows OOB provisioning | `svc_provisioning` | `CyberSim-Lab-ChangeMe!` |
| SQL service account | `CYBERLAB\svc_sql` | `SQLService2012!` |
| SQL Server administrator | `sa` | `CyberSim-SQL-ChangeMe!` |
| ACME application SQL login | `acme_app` | `ACME-App-ChangeMe!` |
| Web service account | `CYBERLAB\svc_web` | `WebService2012!` |
| Backup service account | `CYBERLAB\svc_backup` | `BackupSvc-ChangeMe!2026` |
| Reference ACME-DC administrator | `CYBERLAB\Administrator` | `1qaz2wsx!QAZ@WSX` |
| Reference pfSense lab firewall | `admin` | `pfsense` |
| MAIL-01 puppet mailbox | `jsmith` | `changeme` |

The SQL and web passwords are deliberately stale/weak lab credentials. Their
accounts are configured for RC4 so a sanctioned red-team exercise can produce
real Kerberoasting telemetry. The backup account is configured for AES.

Hypervisor credentials are site-specific and are never a project default. Put
them in an encrypted `group_vars/all/vault.yml`; do not add them to this file.

## Verified reference deployment

- Forest: `cyberlab.acme.com` (`CYBERLAB`)
- Domain controller: `ACME-DC`
- In-band DC address: `10.20.20.10/24`, gateway `10.20.20.1`
- OOB DC address during validation: `192.168.200.101/24`
- In-band ESXi port group: `Vlan20`
- OOB ESXi port group: `Vlan200`
- Inter-VLAN router: `10.20.20.1` on VLAN 20 and `192.168.200.2` on VLAN 200
- Reference pfSense management address: `192.168.200.1`
- Mail server: `mail.cyberlab.acme.com` (`10.20.20.20/24` on VLAN 20)
- File server: `file-01.cyberlab.acme.com` (`10.20.20.30/24` on VLAN 20)
- Web server: `intranet.cyberlab.acme.com` (`10.20.20.40/24` on VLAN 20)
- SQL server: `sql01.cyberlab.acme.com` (`10.20.20.50/24` on VLAN 20)
- Monitoring server (planned): `mon-01.cyberlab.acme.com` (`10.30.30.60/24` on VLAN 30)
- Windows Event Collector: `wec-01.cyberlab.acme.com` (`10.30.30.61/24` on VLAN 30)
- Syslog server: `log-01.cyberlab.acme.com` (`10.30.30.62/24` on VLAN 30)

`deploy_mail_server.yml` installs Postfix and Dovecot, publishes the `mail` A
record and the forest-root MX record, and installs Roundcube at
`https://mail.cyberlab.acme.com/roundcubemail/`. It permits SMTP (25),
authenticated submission (587), IMAP (143), IMAPS (993), and HTTPS (443). The verified reference
deployment accepts `jsmith@cyberlab.acme.com`; its public default is listed
above and can be overridden through `mail_lab_users`.

The sanitized `mail-server.ova` was reimported on the reference ESXi host,
booted at temporary address `10.20.20.21`, and verified to have a unique
machine identity, empty mailbox/database state, working mail authentication,
and a working Roundcube login page. Its checksum and provenance are recorded
under `images/manifests/`.

`deploy_file_server.yml` joins FILE-01 to the domain and publishes `Public`
for authenticated domain users plus a `Finance` share restricted to the
Finance group. The reference deployment adds `jsmith` to Finance. Its
sanitized `file-server.ova` was reimported at temporary address
`10.20.20.31` and verified to contain no share data, machine password, or
Kerberos keytab while regenerating unique machine and SSH identities.

`deploy_web_server.yml` installs the ACME Apache/PHP intranet on WEB-01,
publishes the `intranet` A record, and permits HTTP/HTTPS. The sanitized
`web-server.ova` was clean-imported on the reference ESXi host and verified
for regenerated identity, empty logs/session state, portal content, its JSON
health endpoint, and live employee-directory queries against SQL-01. Its
checksum and provenance are under
`images/manifests/`.

`deploy_sql_server.yml` installs SQL Server 2022 Developer Edition on SQL-01,
publishes its DNS record, opens TCP 1433, and creates the synthetic
`ACMEOperations` database. The sanitized `sql-server.ova` was clean-imported
and verified for unique identity, automatic SQL startup, and retained synthetic
database contents. Rotate the public `sa` and `acme_app` passwords after
deployment outside an isolated training range.

`deploy_syslog_server.yml` configures LOG-01 with UDP/TCP 514, TLS syslog on
6514, a dedicated 100 GB XFS log volume, 30-day rotation, and source-separated
storage under `/var/log/remote`. Forwarding to MON-01 remains disabled until
Wazuh is deployed. The OVA includes a public bootstrap TLS identity; rotate it
after deployment with `-e syslog_tls_regenerate=true` and then return that
variable to its default value.

`deploy_windows_event_collector.yml` configures native source-initiated
Windows Event Forwarding on WEC-01. The linked
`CyberSim-Windows-Event-Forwarding` domain GPO enrolls domain computers at a
60-second refresh interval. WEC-01 collects selected Security, System,
Application, PowerShell, Defender, and Task Scheduler events, then NXLog
Community Edition forwards `ForwardedEvents` as JSON-bearing RFC 5424 syslog
over TLS to LOG-01 on TCP 6514. This is network log collection only; no Wazuh
endpoint agent or endpoint detection policy is installed.

The reference WEC-01 was built from the Windows Server 2012 OVA. That source
image shared the domain SID and had to be run through Sysprep `/generalize`
before joining `cyberlab.acme.com`. Its local bootstrap accounts are
`Administrator` and `exploitable`, both with the changeable lab password
`changeme`. The clean OVA export workflow is under
`images/windows-event-collector/`.

ACME-DC is Windows Server 2012. Current Ansible Windows modules required it to
be upgraded from PowerShell 3.0 to Windows Management Framework 5.1
(`KB3191565`). Native `ansible.windows.win_ping` was verified after the upgrade.

The dual-homed reference DC needs symmetric OOB routing. During validation, a
persistent host route sent management replies for `10.20.20.11/32` through
`192.168.200.2` on the VLAN 200 adapter. Replace that host address with the
actual Ansible control-node address, or install an appropriate subnet route,
if the control node changes.

## Verified Active Directory layout

`build_enterprise_structure.yml` was exercised against ACME-DC and verified to
be idempotent (`changed=0`, `failed=0` on the final repeat run). It creates:

- `OU=CyberSim` with `Tier0-Admins`, `ServiceAccounts`, `Workstations`,
  `Puppets`, and `Groups` sub-OUs;
- global security groups `IT-Admins`, `Finance`, and `HR`;
- `svc_sql` with `MSSQLSvc/sql01.cyberlab.acme.com:1433` and RC4;
- `svc_web` with `HTTP/intranet.cyberlab.acme.com` and RC4;
- `svc_backup` with `svc_backup/veeam.cyberlab.acme.com` and AES128/AES256.

## Rotation

Update public defaults in the active encrypted vault before exposing a range.
The service-account task uses `update_password: on_create`, so changing a vault
value does not rotate an existing AD account automatically. Rotate an existing
account directly or temporarily choose an explicit password-update policy.
