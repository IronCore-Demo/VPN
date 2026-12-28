<#
.SYNOPSIS
    Disconnects from the Vultr WireGuard VPN tunnel.

.DESCRIPTION
    Must be run from an elevated (Administrator) PowerShell prompt.
    Stops and uninstalls the 'WireGuardTunnel$vultr-vpn' Windows service
    and verifies that your public IP is back to your normal connection.

    NOTE: Disconnecting does NOT destroy the Vultr server or stop billing.
    Run .\scripts\windows\teardown.ps1 after disconnecting to stop incurring charges.

.PARAMETER SkipVerify
    Skip the post-disconnect public IP lookup.
#>
[CmdletBinding()]
param(
    [switch]$SkipVerify
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

Assert-IsAdministrator -ScriptName "disconnect.ps1"

$wgGuiExe = Get-WireGuardExePath -ToolName "wireguard.exe"
if (-not $wgGuiExe) {
    Write-Host "ERROR: wireguard.exe was not found." -ForegroundColor Red
    Write-Host "Install WireGuard with:  winget install WireGuard.WireGuard" -ForegroundColor Yellow
    exit 1
}

$expectedIp = Get-ExpectedServerIp
$svc = Get-Service -Name $script:VpnServiceName -ErrorAction SilentlyContinue

if (-not $svc) {
    Write-Host ""
    Write-Host "VPN tunnel service '$($script:VpnServiceName)' is not installed (already disconnected)." -ForegroundColor Yellow
} else {
    Write-Host ""
    Write-Host "Disconnecting WireGuard tunnel '$($script:VpnTunnelName)'..." -ForegroundColor Cyan
    & $wgGuiExe /uninstalltunnelservice $script:VpnTunnelName
    if ($LASTEXITCODE -ne 0) {
        throw "wireguard.exe /uninstalltunnelservice failed with exit code $LASTEXITCODE."
    }

    # Wait until service and adapter are gone
    $removed = $false
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 750
        $svcCheck = Get-Service -Name $script:VpnServiceName -ErrorAction SilentlyContinue
        $adapterCheck = Get-NetAdapter -Name $script:VpnTunnelName -ErrorAction SilentlyContinue
        if (-not $svcCheck -and -not $adapterCheck) {
            $removed = $true
            break
        }
    }

    if (-not $removed) {
        Write-Host "WARNING: Tunnel service or adapter may still be shutting down. Wait a few seconds and retry if needed." -ForegroundColor Yellow
    } else {
        Write-Host "Disconnected successfully." -ForegroundColor Green
    }
}

# Verify public IP reverted
if (-not $SkipVerify) {
    Start-Sleep -Seconds 2
    Write-Host "Checking public IP after disconnect..." -ForegroundColor Cyan
    $info = Get-PublicIpInfo -TimeoutSec 10
    Write-Host "Current IP : $(Format-IpInfo $info)"
    if ($info -and $expectedIp -and ($info.ip.Trim() -eq $expectedIp)) {
        Write-Host ""
        Write-Host "WARNING: Your public IP STILL matches the Vultr VPN server ($expectedIp)!" -ForegroundColor Red
        Write-Host "Check the WireGuard desktop app in case you imported the tunnel manually." -ForegroundColor Yellow
        exit 1
    }
}

if (Test-TerraformHasResources) {
    Write-Host ""
    Write-Host "REMINDER: Your Vultr VPN server is STILL RUNNING and billing hourly." -ForegroundColor Yellow
    Write-Host "          To delete the server and stop billing, run:  .\scripts\windows\teardown.ps1" -ForegroundColor Yellow
    Write-Host ""
}
