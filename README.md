# CyberSim Range Infra

Ansible playbooks that build the Active Directory lab infrastructure a
[CyberSim](../CyberSim) range runs on: a domain controller (cloned from a
VMware template, promoted as the first DC of a fresh forest), a realistic
enterprise OU/group/service-account layout on top of it, and puppet-host
provisioning (domain-joined or local accounts) on the Windows/Linux
machines CyberSim's own agent drives.

## Why this is a separate project from CyberSim

CyberSim's actual job starts *after* a host already has a real, logged-in
user session -- its agent drives whatever's already authenticated there
(a browser, an email client, a file share) to produce genuine activity
and logs. It has no need to own the concern of *how that host got its
account, joined a domain, or ended up with something worth attacking
sitting on the network* -- that's range/infrastructure-building, a
different job done before CyberSim ever launches a run. This repo used to
live inside CyberSim's own tree (`provisioning/`); it was split out once
that distinction became clear, so CyberSim's repo only reflects what
CyberSim (the server/agent/scoring application) actually does, and this
one only reflects building the range it runs against.

## Authorized use only

This provisions a real Active Directory forest with deliberately
misconfigured, kerberoastable service accounts (see "Enterprise
structure" below) -- exactly what makes it useful for validating
detection tooling is what would make it harmful pointed at something you
don't control. Use this only in an environment you own or are explicitly
authorized to build and test in -- a cyber range, an isolated lab, or a
sanctioned engagement with written authorization. Never reuse real
credentials (domain accounts, API keys) in this repo's configs.

## Contents

- `build_domain_controller.yml` + `roles/dc_provision/`,
  `roles/dc_ad_forest/`, `roles/dc_dns_config/` -- clone a DC from a
  prepared template, promote it as the first DC of a new forest, finish
  DNS so in-band clients are ready to join.
- `prepare_dc_template.yml` + `roles/dc_template_prep/` -- one-time:
  generalize an existing Windows Server VM into a powered-off DC source; the
  validated standalone-ESXi deliverable is
  `images/output/domain-controller-base/domain-controller-base.ova`.
- `build_enterprise_structure.yml` + `roles/dc_enterprise_structure/` --
  build a realistic OU/group/service-account layout on an already-
  promoted domain, including deliberately kerberoastable service
  accounts.
- `add_windows_user.yml` / `add_linux_user.yml` -- provision a puppet
  identity on a range host (domain-joined or local, Windows; local,
  Linux) for a CyberSim agent to run as.
- `images/linux-server/` -- build and sanitize a reusable Rocky Linux OVA for
  standalone ESXi; `images/manifests/` records artifact provenance.
- `deploy_mail_server.yml` + `roles/mail_server/` -- configure a cloned Linux
  base as MAIL-01 with Postfix/Dovecot and publish its AD DNS A/MX records.
- `deploy_file_server.yml` + `roles/file_server/` -- join FILE-01 to AD and
  publish authenticated Public and Finance-restricted Samba shares.
- `deploy_web_server.yml` + `roles/web_server/` -- configure WEB-01 as an
  Apache/PHP intranet, connect its employee directory to SQL-01, and publish
  its AD DNS record.
- `deploy_sql_server.yml` + `roles/sql_server/` -- configure SQL-01 with
  Microsoft SQL Server 2022 and a synthetic ACME application database.
- `deploy_syslog_server.yml` + `roles/syslog_server/` -- configure LOG-01 on
  security VLAN 30 with plaintext/TLS syslog and durable source-separated
  storage.
- `scripts/vmware_guestexec.py` -- runs an arbitrary program inside a
  VMware guest over the vSphere/ESXi API (fills a gap `community.vmware`
  doesn't cover).

See `DEVELOPER_NOTES.md` for the full mechanics, standalone-ESXi quirks,
and what's still unverified/unbuilt.

See `ADMIN_NOTES.md` for the intentionally public lab credentials, the
validated ACME reference topology, upgrade prerequisites, routing notes, and
post-deployment rotation guidance.

## Setup

```bash
ansible-galaxy collection install -r requirements.yml
cp group_vars/all/vars.yml.example group_vars/all/vars.yml
cp group_vars/all/vault.yml.example group_vars/all/vault.yml
# fill in vault.yml, then:
ansible-vault encrypt group_vars/all/vault.yml
cp inventory.ini.example inventory.ini
# fill in your OOB-network hosts
```

The Windows provisioning account uses the documented public lab default
`CyberSim-Lab-ChangeMe!`. This is intentional for reproducible public lab
deployments. Change `provisioning_password` in
`group_vars/all/vars.yml` before use anywhere except a fully isolated
range, and update the corresponding local account on each Windows host.

## Usage

```bash
# One-time: generalize a Windows Server VM into an export-ready DC source.
ansible-playbook -i inventory.ini prepare_dc_template.yml --ask-vault-pass

# Per lab: clone the template, promote the forest, finish DNS.
ansible-playbook -i inventory.ini build_domain_controller.yml --ask-vault-pass

# Build the OU/group/kerberoastable-service-account layout.
ansible-playbook -i inventory.ini build_enterprise_structure.yml --ask-vault-pass

# Configure MAIL-01 and publish its A/MX records on ACME-DC.
ansible-playbook -i inventory.ini deploy_mail_server.yml --ask-vault-pass

# Configure the AD-integrated FILE-01 Samba appliance.
ansible-playbook -i inventory.ini deploy_file_server.yml --ask-vault-pass

# Configure the WEB-01 internal Apache/PHP portal.
ansible-playbook -i inventory.ini deploy_web_server.yml --ask-vault-pass

# Configure SQL-01 and publish it on ACME DNS.
ansible-playbook -i inventory.ini deploy_sql_server.yml --ask-vault-pass

# Configure the two-disk LOG-01 central syslog appliance.
ansible-playbook -i inventory.ini deploy_syslog_server.yml --ask-vault-pass

# Provision a puppet identity on a Windows range host (domain-joined by default).
ansible-playbook -i inventory.ini add_windows_user.yml --ask-vault-pass \
  -e "target_user=jsmith target_persona=finance_analyst target_password=REDACTED domain_name=lab.local"

# Provision a puppet identity on a Linux range host (local account only).
ansible-playbook -i inventory.ini add_linux_user.yml \
  -e "target_user=jsmith target_persona=finance_analyst"
```
