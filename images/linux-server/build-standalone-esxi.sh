#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/../.." && pwd)

: "${GOVC_URL:?Set GOVC_URL to https://ESXI/sdk}"
: "${GOVC_USERNAME:?Set GOVC_USERNAME}"
: "${GOVC_PASSWORD:?Set GOVC_PASSWORD}"
export GOVC_INSECURE=${GOVC_INSECURE:-1}
export GOVC_DATACENTER=${GOVC_DATACENTER:-ha-datacenter}
export GOVC_DATASTORE=${GOVC_DATASTORE:-datastore1}

vm_name=${CYBERSIM_BUILD_VM_NAME:-CyberSim-Linux-Base-Build}
build_ip=${CYBERSIM_BUILD_IP:-10.20.20.250}
ssh_user=${CYBERSIM_BUILD_USER:-ansible_svc}
ssh_password=${CYBERSIM_BUILD_PASSWORD:-CyberSim-Lab-ChangeMe!}
installer_iso=${CYBERSIM_INSTALLER_ISO:-ISO/Rocky-9.4-x86_64-dvd.iso}
kickstart_iso=${CYBERSIM_KICKSTART_ISO:-ISO/CyberSim-Linux-Base-kickstart.iso}
output_root="$repo_root/images/output/linux-server-base"

for command in govc ansible sshpass jq hdiutil; do
  command -v "$command" >/dev/null || { echo "missing required command: $command" >&2; exit 1; }
done

if govc find -type m -name "$vm_name" | grep -q .; then
  echo "refusing to overwrite existing VM: $vm_name" >&2
  exit 1
fi
if [[ -e "$output_root" ]]; then
  echo "refusing to overwrite existing output: $output_root" >&2
  exit 1
fi

media_dir=$(mktemp -d /tmp/cybersim-kickstart.XXXXXX)
kickstart_local=$(mktemp /tmp/CyberSim-Linux-Base-kickstart.XXXXXX.iso)
cleanup() {
  rm -f "$kickstart_local"
  rm -rf "$media_dir"
}
trap cleanup EXIT

cp "$script_dir/http/ks.cfg" "$media_dir/ks.cfg"
hdiutil makehybrid -iso -joliet -default-volume-name OEMDRV \
  -o "$kickstart_local" "$media_dir" >/dev/null
govc datastore.upload "$kickstart_local" "$kickstart_iso"

govc vm.create -on=false -c=2 -m=2048 -g=rhel9_64Guest -version=7.0.2 \
  -disk=32G -net=Vlan20 -net.adapter=vmxnet3 \
  -iso="$installer_iso" -iso-datastore="$GOVC_DATASTORE" \
  -annotation='CyberSim generic Rocky Linux base image build' "$vm_name"
second_cdrom=$(govc device.cdrom.add -vm "$vm_name")
govc device.cdrom.insert -vm "$vm_name" -device "$second_cdrom" "$kickstart_iso"
govc device.connect -vm "$vm_name" cdrom-3000 "$second_cdrom"
govc device.boot -vm "$vm_name" -order cdrom,disk
govc vm.power -on "$vm_name"

sleep 10
initial_boot=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.bootTime')
govc vm.keystrokes -vm "$vm_name" -c KEY_UP
govc vm.keystrokes -vm "$vm_name" -c KEY_TAB
govc vm.keystrokes -vm "$vm_name" -s ' inst.text inst.ks=hd:LABEL=OEMDRV:/ks.cfg'
govc vm.keystrokes -vm "$vm_name" -c KEY_ENTER

echo "waiting for installer reboot"
for _ in {1..120}; do
  current_boot=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.bootTime')
  [[ "$current_boot" != "$initial_boot" ]] && break
  sleep 10
done
[[ "$current_boot" != "$initial_boot" ]] || { echo 'installer did not reboot in 20 minutes' >&2; exit 1; }

# ESXi preserves the installer CD boot order. Power off at the post-install
# boot menu, detach both media images, and start the installed disk.
govc vm.power -off "$vm_name"
govc device.boot -vm "$vm_name" -order disk,cdrom
govc device.cdrom.eject -vm "$vm_name" -device cdrom-3000
govc device.cdrom.eject -vm "$vm_name" -device "$second_cdrom"
govc vm.power -on "$vm_name"

govc vm.ip -wait=10m "$vm_name"
export ANSIBLE_HOST_KEY_CHECKING=False OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES
ansible all -i "$build_ip," -u "$ssh_user" -e "ansible_password=$ssh_password" -b \
  -m script -a "$script_dir/scripts/install-baseline.sh"
ansible all -i "$build_ip," -u "$ssh_user" -e "ansible_password=$ssh_password" -b \
  -m script -a "$script_dir/scripts/install-sanitizer.sh"
ansible all -i "$build_ip," -u "$ssh_user" -e "ansible_password=$ssh_password" -b \
  -m reboot -a 'reboot_timeout=600'
ansible all -i "$build_ip," -u "$ssh_user" -e "ansible_password=$ssh_password" -b \
  -m shell -a 'set -e; test "$(getenforce)" = Enforcing; systemctl is-active sshd vmtoolsd chronyd firewalld; systemctl is-enabled cybersim-firstboot-identity.service; python3 --version'

# Run in the background because sanitization intentionally deletes the active
# build network profile before powering off.
sshpass -p "$ssh_password" ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  "$ssh_user@$build_ip" "sudo bash -c 'nohup /usr/local/sbin/cybersim-sanitize-image >/root/cybersim-sanitize.log 2>&1 </dev/null &'"

for _ in {1..60}; do
  power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
  [[ "$power" == poweredOff ]] && break
  sleep 5
done
[[ "$power" == poweredOff ]] || { echo 'sanitizer did not power off the VM' >&2; exit 1; }

mkdir -p "$output_root"
# ESXi 7's standalone OVF importer compares uploaded files with SHA-1. The
# outer OVA is still published with SHA-256 for artifact integrity.
govc export.ovf -vm "$vm_name" -name linux-server-base -sha=1 "$output_root"
artifact_dir="$output_root/linux-server-base"
COPYFILE_DISABLE=1 tar --format ustar -C "$artifact_dir" \
  -cf "$output_root/linux-server-base.ova" \
  linux-server-base.ovf \
  linux-server-base-CyberSim-Linux-Base-Build-0.vmdk \
  linux-server-base.mf
(cd "$output_root" && shasum -a 256 linux-server-base.ova >linux-server-base.ova.sha256)

echo "created $output_root/linux-server-base.ova"
