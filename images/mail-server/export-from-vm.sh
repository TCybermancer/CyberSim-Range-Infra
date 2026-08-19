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

vm_name=${CYBERSIM_MAIL_VM_NAME:-MAIL-01}
vm_ip=${CYBERSIM_MAIL_VM_IP:-10.20.20.20}
ssh_user=${CYBERSIM_MAIL_USER:-ansible_svc}
ssh_password=${CYBERSIM_MAIL_PASSWORD:-CyberSim-Lab-ChangeMe!}
snapshot_name=${CYBERSIM_MAIL_EXPORT_SNAPSHOT:-pre-mail-ova-export}
output_root="$repo_root/images/output/mail-server"

for command in govc ansible sshpass jq tar shasum; do
  command -v "$command" >/dev/null || {
    echo "missing required command: $command" >&2
    exit 1
  }
done

[[ ! -e "$output_root" ]] || {
  echo "refusing to overwrite existing output: $output_root" >&2
  exit 1
}

if ! govc snapshot.tree -vm "$vm_name" | grep -Fxq "$snapshot_name"; then
  govc snapshot.create -vm "$vm_name" "$snapshot_name"
fi

export ANSIBLE_HOST_KEY_CHECKING=False OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES
(
  cd "$script_dir"
  ansible all -i "$vm_ip," -u "$ssh_user" \
    -e "ansible_password=$ssh_password" -b \
    -m script -a scripts/sanitize-mail-appliance.sh
)

# The generic sanitizer removes machine/SSH/network identity and powers off.
sshpass -p "$ssh_password" ssh \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  "$ssh_user@$vm_ip" \
  "sudo bash -c 'nohup /usr/local/sbin/cybersim-sanitize-image >/root/cybersim-sanitize.log 2>&1 </dev/null &'"

for _ in {1..60}; do
  power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
  [[ "$power" == poweredOff ]] && break
  sleep 5
done
[[ "$power" == poweredOff ]] || {
  echo 'mail appliance sanitizer did not power off the VM' >&2
  exit 1
}

mkdir -p "$output_root"
govc export.ovf -vm "$vm_name" -name mail-server -sha=1 "$output_root"
artifact_dir="$output_root/mail-server"
vmdks=("$artifact_dir"/*.vmdk)
[[ ${#vmdks[@]} -eq 1 && -f "${vmdks[0]}" ]] || {
  echo 'expected exactly one exported VMDK' >&2
  exit 1
}
vmdk_name=$(basename "${vmdks[0]}")
COPYFILE_DISABLE=1 tar --format ustar -C "$artifact_dir" \
  -cf "$output_root/mail-server.ova" \
  mail-server.ovf "$vmdk_name" mail-server.mf
(cd "$output_root" && shasum -a 256 mail-server.ova >mail-server.ova.sha256)

# Return the reference VM to its known-good pre-export state.
govc snapshot.revert -vm "$vm_name" "$snapshot_name"
power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
if [[ "$power" != poweredOn ]]; then
  govc vm.power -on "$vm_name"
fi

echo "created $output_root/mail-server.ova"
echo "the temporary snapshot remains until the OVA redeployment test passes"
