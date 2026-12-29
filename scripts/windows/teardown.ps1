<#
.SYNOPSIS
    Destroys the Vultr VPN server, firewall, startup script, and local VPN config to stop billing.

.DESCRIPTION
    Safety guard: Refuses to run if you are still connected to the VPN!
    Checks:
      1. WireGuard Windows service ('WireGuardTunnel$vultr-vpn')
      2. WireGuard network adapter ('vultr-vpn')
      3. Current public IP compared against the provisioned Vultr server IP

    If disconnected, runs 'terraform destroy' and removes local ephemeral VPN files (.vpn\).

.PARAMETER Force
    Skip the interactive confirmation prompt before destroying the Vultr resources.
    (Does NOT bypass the active VPN connection safety guard!)
#>
[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

Assert-ToolAvailable -Name "terraform" -InstallHint "winget install Hashicorp.Terraform" | Out-Null

$expectedIp = Get-ExpectedServerIp
$state      = Get-VpnState

# --- CRITICAL SAFETY GUARD: block teardown while connected to the VPN ---
Write-Host ""
Write-Host "Checking that you are disconnected from the VPN..." -ForegroundColor Cyan
$conn = Get-VpnConnectionStatus -ExpectedServerIp $expectedIp

if ($conn.IsConnected) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host " TEARDOWN BLOCKED: YOU ARE STILL CONNECTED TO THE VPN!" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    foreach ($reason in $conn.Reasons) {
        Write-Host "  - $reason" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host " Destroying the server while connected would cut off your connection" -ForegroundColor White
    Write-Host " and could leave Terraform state inconsistent." -ForegroundColor White
    Write-Host ""
    Write-Host " Disconnect first (as Administrator):" -ForegroundColor Cyan
    Write-Host "   .\scripts\windows\disconnect.ps1"
    Write-Host " Then re-run:" -ForegroundColor Cyan
    Write-Host "   .\scripts\windows\teardown.ps1"
    Write-Host ""
    exit 1
}

# Check if there is anything to destroy
if (-not (Test-TerraformHasResources)) {
    Write-Host "No active Vultr resources found in Terraform state." -ForegroundColor Yellow
    if (Test-Path $script:VpnDir) {
        Write-Host "Cleaning up leftover local files in $($script:VpnDir)..." -ForegroundColor Cyan
        Remove-Item -Path $script:VpnDir -Recurse -Force
    }
    Write-Host "Everything is already torn down. No server billing from this project." -ForegroundColor Green
    exit 0
}

Assert-VultrApiKey

# Display what will be destroyed and ask confirmation (unless -Force)
Write-Host ""
Write-Host "Ready to destroy the following Vultr VPN deployment:" -ForegroundColor Yellow
if ($state) {
    Write-Host "  Instance ID : $($state.instance_id)"
    Write-Host "  Server IP   : $($state.server_ip)"
    Write-Host "  Region      : $($state.city), $($state.country) ($($state.region))"
    Write-Host "  Plan        : $($state.plan)"
} elseif ($expectedIp) {
    Write-Host "  Server IP   : $expectedIp"
}
Write-Host "  Resources   : Vultr instance, firewall group & rules, startup script"
Write-Host "  Local files : $($script:VpnDir) (keys, client config, state metadata)"
Write-Host ""

if (-not $Force) {
    $confirm = Read-Host "Destroy everything now to stop Vultr billing? (yes/no)"
    if ($confirm.Trim().ToLower() -notin @("y", "yes")) {
        Write-Host "Teardown cancelled. The Vultr server is STILL RUNNING and billing." -ForegroundColor Yellow
        exit 0
    }
}

# --- Run terraform destroy ---
Write-Host ""
Write-Host "Running terraform destroy..." -ForegroundColor Cyan
if (Test-Path $script:TfVarsFile) {
    & terraform "-chdir=$($script:TerraformDir)" destroy -auto-approve -input=false "-var-file=$($script:TfVarsFile)"
} else {
    # Fallback in case .vpn\terraform.tfvars.json was manually deleted
    $fallbackRegion = if ($state -and $state.region) { $state.region } else { "ewr" }
    & terraform "-chdir=$($script:TerraformDir)" destroy -auto-approve -input=false `
        "-var=region=$fallbackRegion" `
        "-var=server_private_key=unused-during-destroy" `
        "-var=client_public_key=unused-during-destroy"
}

if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "ERROR: terraform destroy failed with exit code $LASTEXITCODE." -ForegroundColor Red
    Write-Host "Check the Vultr dashboard (https://my.vultr.com/) to verify the server is deleted so billing stops." -ForegroundColor Yellow
    exit 1
}

# --- Clean up local ephemeral VPN keys & configs ---
if (Test-Path $script:VpnDir) {
    Write-Host "Removing local VPN keys and config ($($script:VpnDir))..." -ForegroundColor Cyan
    Remove-Item -Path $script:VpnDir -Recurse -Force
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " TEARDOWN COMPLETE - BILLING STOPPED" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host " All Vultr resources (server, firewall, startup script) and"
Write-Host " local ephemeral WireGuard keys have been deleted."
Write-Host ""
Write-Host " Run .\scripts\windows\setup.ps1 whenever you need a VPN again." -ForegroundColor Cyan
Write-Host ""
