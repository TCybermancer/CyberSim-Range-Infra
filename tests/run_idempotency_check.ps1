<#
.SYNOPSIS
  Runs an Ansible playbook against the live environment twice and fails
  if the second run reports any changes -- the standard idempotency
  check for playbooks that claim to be safe to re-run (see
  roles/dc_enterprise_structure's header comment, roles/dc_dns_config).

.DESCRIPTION
  First run is expected to change things (or not, if already applied).
  Second run's PLAY RECAP must show changed=0 across every host --
  anything else means a task is doing unconditional work every run
  (missing a changed_when:, a loop that's not actually idempotent,
  etc.) instead of only touching state that's actually out of spec.

.PARAMETER Playbook
  Path to the playbook to check, e.g. build_enterprise_structure.yml

.PARAMETER ExtraArgs
  Everything else to pass through to ansible-playbook verbatim, e.g.
  '-e domain_name=lab.local --ask-vault-pass'

.EXAMPLE
  ./tests/run_idempotency_check.ps1 -Playbook build_enterprise_structure.yml `
    -ExtraArgs '-e domain_name=lab.local --ask-vault-pass'
#>
param(
    [Parameter(Mandatory = $true)][string]$Playbook,
    [string]$ExtraArgs = "",
    [string]$Inventory = "inventory.ini"
)

function Get-RecapChangedTotal([string]$Output) {
    $total = 0
    foreach ($line in ($Output -split "`n")) {
        if ($line -match 'changed=(\d+)') {
            $total += [int]$Matches[1]
        }
    }
    return $total
}

function Invoke-Playbook([string]$Label) {
    Write-Host "`n=== Run $Label : ansible-playbook -i $Inventory $Playbook $ExtraArgs ===" -ForegroundColor Cyan
    $cmd = "ansible-playbook -i `"$Inventory`" `"$Playbook`" $ExtraArgs"
    $output = Invoke-Expression $cmd 2>&1 | Tee-Object -Variable capturedLines | Out-String
    if ($LASTEXITCODE -ne 0) {
        Write-Host $output
        throw "Run $Label failed (exit $LASTEXITCODE) -- fix the run itself before checking idempotency."
    }
    return $output
}

$firstRunOutput = Invoke-Playbook -Label "1 (baseline)"
$firstChanged = Get-RecapChangedTotal $firstRunOutput
Write-Host "Run 1 total changed: $firstChanged"

$secondRunOutput = Invoke-Playbook -Label "2 (idempotency check)"
$secondChanged = Get-RecapChangedTotal $secondRunOutput

Write-Host "`nRun 2 total changed: $secondChanged"

if ($secondChanged -ne 0) {
    Write-Host "`n--- Run 2 full output (for diagnosing which task(s) changed again) ---" -ForegroundColor Yellow
    Write-Host $secondRunOutput
    throw "$Playbook is NOT idempotent: second consecutive run reported changed=$secondChanged (expected 0). See output above for which task(s) fired again."
}

Write-Host "`n$Playbook is idempotent: second run reported changed=0." -ForegroundColor Green
