# Reusable range images

This directory builds identity-free base images. A base image contains the
operating system, VMware Tools, SSH, Python, and common administration tools;
deployment playbooks assign its hostname, addresses, VLANs, roles, and service
credentials after cloning.

## Linux base

`linux-server/build-standalone-esxi.sh` installs Rocky Linux from the ISO already
on the reference ESXi datastore. The temporary build VM uses `Vlan20` and the
reserved build address `10.20.20.250`; do not use that address for another host
while a build is running.

The script uses `govc` because this standalone ESXi 7 host exposes the SOAP API
but returns HTTP 400 from the REST session endpoint required by the modern
Packer vSphere plugin. A vCenter-backed deployment can use Packer's
`vsphere-iso` builder; the unattended Kickstart and guest scripts are reusable
with either backend.

```bash
export GOVC_URL='https://ESXI/sdk'
export GOVC_USERNAME='root'
export GOVC_PASSWORD='...'
export GOVC_INSECURE=1
images/linux-server/build-standalone-esxi.sh
```

The script builds, validates, sanitizes, powers off, and exports a VM named
`CyberSim-Linux-Base-Build`. It refuses to overwrite an existing VM or output
directory.

OVA files and build caches are ignored. Check in the generated manifest and
SHA-256 file under `images/manifests/` so an artifact can always be traced back
to the source commit that produced it.

## Mail appliance

After `deploy_mail_server.yml` and `tests/smoke/50_mail_server.smoke.yml` pass,
`mail-server/export-from-vm.sh` snapshots MAIL-01, clears mail/user/session
data, runs the generic identity sanitizer, and exports `mail-server.ova`. It
then reverts and powers on the reference VM, leaving the snapshot in place
until a redeployment test confirms that the OVA is usable.

## File appliance

After `deploy_file_server.yml` and `tests/smoke/60_file_server.smoke.yml` pass,
`file-server/export-from-vm.sh` snapshots FILE-01, clears share content and
local AD machine secrets, runs the generic identity sanitizer, and exports
`file-server.ova`. It restores the live reference VM after the export and
leaves the snapshot until the clean OVA import test passes.

## Web appliance

After `deploy_web_server.yml` and `tests/smoke/70_web_server.smoke.yml` pass,
`web-server/export-from-vm.sh` snapshots WEB-01, clears Apache logs and PHP
session data, runs the generic identity sanitizer, and exports
`web-server.ova`. It restores the live reference VM after export and retains
the snapshot until a clean OVA import test passes.

On hosts that reject flat-disk allocation, import with a `govc import.spec`
options file whose `DiskProvisioning` value is `thin`. A full memory
reservation may also be required when that host cannot allocate VM swap files.

## SQL appliance

After `deploy_sql_server.yml` and `tests/smoke/80_sql_server.smoke.yml` pass,
`sql-server/export-from-vm.sh` snapshots SQL-01, clears SQL operational logs
while retaining the synthetic ACME database, runs the generic identity
sanitizer, and exports `sql-server.ova`. It restores the live reference VM and
retains the snapshot until the clean OVA import test passes.

## Syslog appliance

After `deploy_syslog_server.yml` and `tests/smoke/90_syslog_server.smoke.yml`
pass, `syslog-server/export-from-vm.sh` snapshots LOG-01, removes collected
events and forwarding queues, runs the generic identity sanitizer, and exports
the system and dedicated 100 GB log disks as `syslog-server.ova`. The bundled
TLS key is a public lab bootstrap identity; set `syslog_tls_regenerate=true`
on the first trusted deployment to rotate it.

## Windows Event Collector appliance

WEC-01 is based on the supplied Windows Server 2012 OVA. The source must be
Sysprep-generalized because its original machine SID matches the reference
domain. Install WMF 5.1 (`KB3191565`) and NXLog Community Edition before
sanitizing the image. Remove domain membership, WEC subscriptions, collected
events, NXLog runtime data, temporary installers, and the datastore-backed
CD-ROM device before export.

`windows-event-collector/export-from-vm.sh` exports the already sanitized and
powered-off WEC-01, packages `windows-event-collector.ova`, hashes it, then
restores the validated reference snapshot. Deploy the OVA on `Vlan30`, boot it
with DHCP for initial access (`Administrator` / `changeme`), assign its final
network identity, join it to the domain, and run
`deploy_windows_event_collector.yml`.

## Domain controller base

`images/output/domain-controller-base/domain-controller-base.ova` is a clean,
pre-promotion Windows Server 2012 base. It is Sysprep-generalized, remains in
`WORKGROUP`, and uses `exploitable` / `changeme` for the public lab bootstrap.
Import its single NIC on `Vlan200` for OOB preparation. A deployed domain
controller must also receive an in-band NIC on `Vlan20`; AD DS/DNS services use
the static in-band address while Ansible/WinRM stays on OOB.

The artifact was clean-import tested on standalone ESXi 7.0.3. This host does
not support inventory template conversion or `CloneVM_Task`; redeploy the OVA
or use a `vmkfstools -i` disk copy plus VM registration. When macOS packages an
OVA, use `COPYFILE_DISABLE=1 tar --format ustar --no-xattrs` so hidden PAX
metadata does not precede the OVF descriptor.

## Monitoring appliance

MON-01 combines network-only Wazuh ingestion with a Snort 3 sensor. Attach its
first VMXNET3 adapter to `Vlan30` and its second adapter to the promiscuous
`Sensor-Vlan30` port group. After the monitoring smoke test passes,
`monitoring-server/export-from-vm.sh` removes collected Wazuh/Snort telemetry,
clears machine and network identity, exports both disks, and restores the live
reference VM from its pre-export snapshot.
