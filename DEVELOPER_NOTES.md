# Developer Notes

Migrated out of [CyberSim](../CyberSim)'s own `DEVELOPER_NOTES.md` when
this repo split off -- see this repo's `README.md` for why. Content below
is otherwise unchanged from what was written there, since the mechanics
themselves didn't change, only which repo they live in.

## Network model

Every host this provisions is dual-homed, matching the range topology
CyberSim's own agent expects:

- **NIC1 (in-band)**: same network/VLAN/DNS whatever detection tooling
  under test actually monitors. This is what the domain controller
  itself serves, and what a domain-join's actual LDAP/Kerberos/DNS
  traffic to the DC rides.
- **NIC2 (OOB)**: separate, non-routed management network. Carries every
  bit of Ansible/WinRM/SSH provisioning traffic in this repo, including
  the *command* that triggers a domain-join (WinRM) -- only the join's
  own resulting network traffic rides in-band, driven by the target
  host's own default DNS resolution, not by anything this repo controls
  directly.

The OOB network must have **no route** to/from the in-band network -- not
just a firewall rule. `inventory.ini`'s `windows_hosts`/`linux_hosts`/
`domain_controller` groups should resolve to OOB IPs only.

## Provisioning a lab domain controller

`build_domain_controller.yml` clones a lab Active Directory domain
controller from a prepared VMware template, promotes it as the first DC
of a brand-new forest, and finishes DNS (AD-integrated forward zone,
reverse lookup zone, external forwarder) so client machines on the
in-band network are actually ready to join -- not just installed.
Dual-homed like every other range host: an OOB NIC (DHCP) carries all
Ansible/WinRM traffic below, the in-band NIC is what the domain actually
serves.

**One-time template prep** (`prepare_dc_template.yml` +
`roles/dc_template_prep/`): generalizes an existing, already-installed
Windows Server VM into a reusable powered-off source via sysprep. Runs entirely
over VMware guest operations (`scripts/vmware_guestexec.py` --
community.vmware ships modules for guest file copy/fetch, but none that
run an arbitrary program in the guest, so this fills that gap directly
against the vSphere/ESXi API) rather than WinRM, since the source VM may
not even be on a network the control node can reach yet.

There's exactly one step in that role that cannot be automated
headlessly, by Windows' own design rather than a limitation of this
playbook: any *non-console* admin action from a local account other
than the built-in RID-500 `Administrator` gets a UAC-filtered token (this
is the same restriction that makes plain WinRM/PsExec-style remote admin
fail for a custom local admin account until
`LocalAccountTokenFilterPolicy` is set) -- and setting that registry key
is itself an admin action, so it can't bootstrap itself. Log into the
source VM's console once (the ESXi web UI is fine), elevate, and run
`roles/dc_template_prep/files/bootstrap_console.ps1`. Everything after
that -- unjoining any existing domain, copying the sysprep answer file, and
generalizing -- is scripted. This standalone ESXi 7 host supports neither
inventory template conversion nor `CloneVM_Task`; export/import the validated
domain-controller-base OVA (or use `vmkfstools -i`) instead.

**Per-deployment with vCenter** (`build_domain_controller.yml` +
`roles/dc_provision/`, `roles/dc_ad_forest/`, `roles/dc_dns_config/`):
prompts for the domain name, DC hostname, in-band network CIDR (the
static IP defaults to that network's `.2`), which port group is in-band
vs. OOB, the DNS forwarder, and the DSRM password; clones the template
with a dual-NIC VMware guest customization spec; registers the new DC as
an in-memory Ansible host once its OOB NIC gets a DHCP lease;
`microsoft.ad.domain` installs AD DS + DNS and promotes the forest; then
DNS gets finished off (forwarder, reverse zone, scavenging, firewall
rule groups, NIC network-category fix so Windows Firewall's Public
profile doesn't block AD/DNS traffic from clients).

Standalone-ESXi-specific quirks worth knowing if you touch these roles:
`community.vmware.vmware_guest` has no vCenter to infer a datacenter
from, so `folder` must be given explicitly as `/ha-datacenter/vm` --
that's always the datacenter name a standalone ESXi host reports, not a
per-environment value. There's also no REST "convert VM to template"
equivalent without vCenter, so `dc_template_prep` resolves the VM's
numeric vmid via `vim-cmd vmsvc/getallvms` and calls `vim-cmd
vmsvc/markastemplate <vmid>` directly over SSH to the host (see the
`[esxi]` group in `inventory.ini.example`) instead.

See `group_vars/all/vars.yml.example` and `vault.yml.example` for what to
copy, fill in, and (for the vault file) encrypt with `ansible-vault
encrypt group_vars/all/vault.yml` before running either playbook.

## Enterprise structure and puppet-host domain-join

A freshly-promoted forest from `build_domain_controller.yml` is a bare
skeleton -- no OUs, no groups, no service accounts, nothing for a red
team to actually work against. Two things fix that, run in this order:

1. **`build_enterprise_structure.yml`** (`roles/dc_enterprise_structure/`):
   builds an `OU=CyberSim` tree (`Tier0-Admins`, `ServiceAccounts`,
   `Workstations`, `Puppets`, `Groups`), a handful of department-flavored
   security groups, and a handful of service accounts with real SPNs
   (`svc_sql` -> `MSSQLSvc/sql01.<domain>:1433`, `svc_web` ->
   `HTTP/intranet.<domain>`, `svc_backup` -> `svc_backup/veeam.<domain>`).
   `svc_sql` and `svc_web` are deliberately configured the way a real,
   neglected enterprise service account often is: RC4 still permitted
   (`msDS-SupportedEncryptionTypes` left at `4` instead of forced to
   AES-only) and a password that's never rotated. That's not an
   oversight -- it's the actual misconfiguration that makes Kerberoasting
   viable at all, so a couple of accounts need to have it on purpose, the
   same deliberate-documented-gap spirit as CyberSim's own
   `should_alert: true` scenario steps. **Nothing in this repo performs
   the roast** -- that's on the red team's own tooling (Rubeus,
   Impacket's `GetUserSPNs.py`, PowerView, etc.), now pointed at
   something real instead of nothing.

   The signal a blue team should be watching for: Windows Security Event
   ID **4769** ("A Kerberos service ticket was requested") with **Ticket
   Encryption Type `0x17`** (RC4-HMAC) against one of these SPNs -- a
   burst of 4769s across many SPNs in a short window from one account is
   the other classic tell (broad enumeration, not routine service use).

2. **`add_windows_user.yml`**: domain-joins the Windows host by default
   (`domain_join: true`) via `microsoft.ad.membership` (not
   `ansible.windows.win_domain_membership` -- that module was removed in
   `ansible.windows` 3.0.0+, and `requirements.yml` pins it as `>=2.0.0`
   with no upper bound, so a fresh collection install would silently pull
   a version that no longer has it), with `reboot: true` handling the
   post-join reboot automatically, and creates the puppet persona as a
   real AD user (`OU=Puppets,OU=CyberSim,...`) rather than a same-named-
   but-different-SID local account -- that's what the host actually logs
   on as, so there's a genuine Kerberos logon session behind it rather
   than just a look-alike. The computer object lands directly in
   `OU=Workstations,OU=CyberSim,...` via `microsoft.ad.membership`'s
   `domain_ou_path` at join time -- no separate post-join "move it" step
   needed. `create_local_account: true` still creates a
   plain local Windows account alongside (or instead of, with
   `domain_join: false`) the domain identity -- the pre-existing behavior
   is fully preserved behind that toggle, it's just no longer the
   default. Needs a dedicated join credential
   (`vault_domain_join_user`/`vault_domain_join_password` --
   intentionally separate from the template-prep and WinRM-provisioning
   credentials already in `vault.yml.example`, since domain-join needs
   real "join a computer to the domain" rights).

   Domain-join itself needs the target's *in-band* NIC to already resolve
   the domain via DNS pointed at the DC -- that's what `dc_dns_config`'s
   reverse-zone/forwarder work already sets up for in-band clients. WinRM
   (OOB) only drives the join *command*; the actual join traffic
   (LDAP/Kerberos/DNS to the DC) rides whatever NIC the host's default DNS
   resolution uses.

   Linux puppet hosts are **not** domain-joined by anything here --
   `add_linux_user.yml` is unchanged. Realm-joining Linux (sssd/realmd)
   is a different enough problem to be its own piece of work; see "Still
   stubbed" below.

   Every `microsoft.ad.*` parameter shape used above (`spn: {set: [...]}`,
   `attributes: {set: {msDS-SupportedEncryptionTypes: N}}` as a bare int,
   `microsoft.ad.membership`'s `domain_ou_path`/`reboot`, `name`+`path`
   without `identity` being the documented idempotent lookup for
   newly-created objects) has been checked against the collection's
   current published docs -- not just guessed.

## Credential/vault conventions

- Two-file split: `group_vars/all/vars.yml.example` (non-secret defaults/
  references) -> copy to `vars.yml`; `group_vars/all/vault.yml.example`
  (secrets) -> copy to `vault.yml` and encrypt with `ansible-vault
  encrypt group_vars/all/vault.yml`.
- Naming convention: every secret is `vault_<name>` in `vault.yml` (e.g.
  `vault_esxi_password`, `vault_domain_join_password`,
  `vault_svc_sql_password`), then referenced (not duplicated) from the
  corresponding non-prefixed variable in `vars.yml` (e.g.
  `esxi_password: "{{ vault_esxi_password }}"`). `group_vars/all/` auto-
  loads for every play, so `vault_<name>` values are available anywhere
  without an explicit `vars_files:`.
- Playbooks are run with `--ask-vault-pass`.
- Inline secrets in playbooks are avoided; pass a password like
  `target_password` as an `ansible-vault encrypt_string` value or via
  `--ask-vault-pass` with a vars file, not typed in cleartext on a real
  shared shell.
- `inventory.ini.example` also references `vault_provisioning_password`
  under `[windows_hosts:vars]` for the shared WinRM provisioning account,
  following the same `vault_<name>` pattern outside of `group_vars` too.
- `no_log: true` is used on tasks handling credentials (e.g. throughout
  `dc_template_prep`, and the service-account loop in
  `dc_enterprise_structure`).

Any new secret should follow this exact pattern: add `vault_<name>` to
`vault.yml.example`/`vault.yml`, reference it as `<name>: "{{
vault_<name> }}"` in `vars.yml.example`/`vars.yml`, and never inline it in
a playbook or task.

## What's verified vs. not

**Verified by hand / real infrastructure:**
- The existing ACME-DC forest and DNS were exercised on real infrastructure.
- The pre-promotion DC-base OVA was generalized and clean-import validated.
  Standalone ESXi template conversion and CloneVM_Task were explicitly tested
  and are unsupported; the deployment role still needs an OVA-import path.
- The enterprise OU/group/service-account structure was deployed against the
  existing `cyberlab.acme.com` forest on Windows Server 2012, directly checked
  with the Active Directory PowerShell module, and verified idempotent.

**Not yet run against a real DC:**
- The workstation domain-join flow (`add_windows_user.yml`'s
  `microsoft.ad.membership` path) -- every remaining `microsoft.ad.*` parameter
  shape has been checked against the collection's published docs, and
  the underlying logic is unit-tested where it can be (pure Python
  helpers aren't the shape of this repo -- it's Ansible YAML, verified by
  running it for real), but an actual end-to-end run against a live DC is
  the real next test. Once you have one up:
  1. `ansible-playbook -i inventory.ini build_enterprise_structure.yml --ask-vault-pass`
     -- confirm via `dsa.msc`/`Get-ADOrganizationalUnit`/
     `Get-ADUser -Properties ServicePrincipalName` that the OU tree,
     groups, and SPN-bearing service accounts exist as expected, and that
     `setspn -T <domain> -Q */*` lists the new SPNs.
  2. `ansible-playbook -i inventory.ini add_windows_user.yml --ask-vault-pass -e "..."`
     against a real Windows host -- confirm it actually joins the domain
     (`Get-ComputerInfo`/`whoami` post-reboot shows the domain), the
     computer object lands in `OU=Workstations`, and the matching AD user
     account exists in the right OU. Re-run with `-e domain_join=false
     create_local_account=true` to confirm the old local-only path still
     works unchanged.
  3. Hand off to a red team: from a host with network line-of-sight to
     the domain and the new service accounts' credentials (or just a
     low-priv domain user, since SPN enumeration only needs
     authenticated LDAP read), run Kerberoasting tooling and confirm it
     successfully requests and cracks a TGS for `svc_sql`/`svc_web` --
     then confirm the DC's Security event log actually recorded the
     corresponding 4769/RC4 event.

## Still stubbed / not yet built

1. Linux puppet hosts aren't domain-joined -- only Windows hosts get the
   `microsoft.ad.membership` treatment in `add_windows_user.yml`. Realm-
   joining Linux to the same AD domain (sssd/realmd, `community.general.
   realm_membership` or equivalent) is different enough work to be its
   own follow-up, not built here.
2. No member servers exist behind the SPNs `build_enterprise_structure.yml`
   creates -- they're real AD objects with real SPNs, but nothing's
   actually running the SQL/web/backup service they name. Standing up
   real member servers (a SQL box, a web server) so the SPNs correspond
   to genuinely running services is a natural, scoped-out-for-now
   follow-up for more realism.
3. No Tier 0 enforcement -- `OU=Tier0-Admins` exists as a place to put
   privileged identities, but nothing restricts logon rights or group
   membership based on it yet.
