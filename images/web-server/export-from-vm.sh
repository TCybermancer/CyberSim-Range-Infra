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

vm_name=${CYBERSIM_WEB_VM_NAME:-WEB-01}
vm_ip=${CYBERSIM_WEB_VM_IP:-10.20.20.40}
ssh_user=${CYBERSIM_WEB_USER:-ansible_svc}
ssh_password=${CYBERSIM_WEB_PASSWORD:-CyberSim-Lab-ChangeMe!}
snapshot_name=${CYBERSIM_WEB_EXPORT_SNAPSHOT:-pre-web-ova-export}
output_root="$repo_root/images/output/web-server"

for command in govc ansible jq tar shasum; do
  command -v "$command" >/dev/null || {
    echo "missing required command: $command" >&2
    exit 1
  }
done

[[ ! -e "$output_root" ]] || {
  echo "refusing to overwrite existing output: $output_root" >&2
  exit 1
}

export GOVC_GUEST_LOGIN="$ssh_user:$ssh_password"
govc guest.run -vm "$vm_name" /usr/bin/sudo -n /usr/bin/sync

if ! govc snapshot.tree -vm "$vm_name" | grep -Fxq "$snapshot_name"; then
  # Disk state is sufficient for the restore and avoids a multi-gigabyte
  # memory checkpoint that some standalone ESXi datastores cannot allocate.
  govc snapshot.create -m=false -q=true -vm "$vm_name" "$snapshot_name"
fi

export ANSIBLE_HOST_KEY_CHECKING=False OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES
(
  cd "$script_dir"
  ansible all -i "$vm_ip," -u "$ssh_user" \
    -e "ansible_password=$ssh_password" -b \
    -m script -a scripts/sanitize-web-appliance.sh
)

govc guest.run -vm "$vm_name" /usr/bin/sudo -n \
  /usr/bin/systemd-run --unit=cybersim-sanitize-image \
  /usr/local/sbin/cybersim-sanitize-image || true

for _ in {1..60}; do
  power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
  [[ "$power" == poweredOff ]] && break
  sleep 5
done
[[ "$power" == poweredOff ]] || {
  echo 'web appliance sanitizer did not power off the VM' >&2
  exit 1
}

mkdir -p "$output_root"
govc export.ovf -vm "$vm_name" -name web-server -sha=1 "$output_root"
artifact_dir="$output_root/web-server"
vmdks=("$artifact_dir"/*.vmdk)
[[ ${#vmdks[@]} -eq 1 && -f "${vmdks[0]}" ]] || {
  echo 'expected exactly one exported VMDK' >&2
  exit 1
}
vmdk_name=$(basename "${vmdks[0]}")
COPYFILE_DISABLE=1 tar --format ustar -C "$artifact_dir" \
  -cf "$output_root/web-server.ova" \
  web-server.ovf "$vmdk_name" web-server.mf
(cd "$output_root" && shasum -a 256 web-server.ova >web-server.ova.sha256)

govc snapshot.revert -vm "$vm_name" "$snapshot_name"
power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
if [[ "$power" != poweredOn ]]; then
  govc vm.power -on "$vm_name"
fi

echo "created $output_root/web-server.ova"
echo "the temporary snapshot remains until the OVA redeployment test passes"
