#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/../.." && pwd)

: "${GOVC_URL:?Set GOVC_URL to https://ESXI/sdk}"
export GOVC_INSECURE=${GOVC_INSECURE:-1}
export GOVC_DATACENTER=${GOVC_DATACENTER:-ha-datacenter}
export GOVC_DATASTORE=${GOVC_DATASTORE:-datastore1}

vm_name=${CYBERSIM_WEC_VM_NAME:-WEC-01}
snapshot_name=${CYBERSIM_WEC_EXPORT_SNAPSHOT:-wec01-configured-20260819}
output_root="$repo_root/images/output/windows-event-collector"
artifact_dir="$output_root/windows-event-collector"

for command in govc jq tar shasum; do
  command -v "$command" >/dev/null || {
    echo "missing required command: $command" >&2
    exit 1
  }
done

[[ ! -e "$output_root" ]] || {
  echo "refusing to overwrite existing output: $output_root" >&2
  exit 1
}

power=$(govc vm.info -json "$vm_name" | jq -r '.virtualMachines[0].runtime.powerState')
[[ "$power" == poweredOff ]] || {
  echo "$vm_name must already be sanitized, generalized, and powered off" >&2
  exit 1
}
govc snapshot.tree -vm "$vm_name" | grep -Fxq "$snapshot_name" || {
  echo "required recovery snapshot not found: $snapshot_name" >&2
  exit 1
}

# The source OVA carries a datastore-backed VMware Tools ISO. Leaving that
# device attached creates a non-portable FileNotFound backing in the OVF.
while read -r device _; do
  [[ "$device" == cdrom-* ]] && govc device.remove -vm "$vm_name" "$device"
done < <(govc device.ls -vm "$vm_name")

mkdir -p "$output_root"
govc export.ovf -vm "$vm_name" -name windows-event-collector -sha=1 "$output_root"
COPYFILE_DISABLE=1 tar --format ustar -C "$artifact_dir" \
  -cf "$output_root/windows-event-collector.ova" \
  windows-event-collector.ovf \
  "windows-event-collector-${vm_name}-1.vmdk" \
  windows-event-collector.mf
(cd "$output_root" && shasum -a 256 windows-event-collector.ova >windows-event-collector.ova.sha256)

govc snapshot.revert -vm "$vm_name" "$snapshot_name"
govc vm.power -on "$vm_name"

echo "created $output_root/windows-event-collector.ova"
echo "restored $vm_name from $snapshot_name"
echo "the recovery snapshot remains until clean-import validation passes"
