<#
.SYNOPSIS
    Connects to the provisioned Vultr WireGuard VPN and verifies your public IP & location.

.DESCRIPTION
    Must be run from an elevated (Administrator) PowerShell prompt because WireGuard
    on Windows installs the tunnel as a Windows service.

    After connecting, this script polls a public IP geolocation service (ipinfo.io,
    with fallback to ipapi.co / ipwho.is) until traffic exits from the Vultr server IP.
    This automatically waits while the new server finishes its first-boot bootstrap.

.PARAMETER WaitSeconds
    Maximum seconds to wait for the tunnel to pass traffic and match the server IP (default: 180).
#>
[CmdletBinding()]
param(
    [int]$WaitSeconds = 180
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

Assert-IsAdministrator -ScriptName "connect.ps1"

$wgGuiExe = Get-WireGuardExePath -ToolName "wireguard.exe"
if (-not $wgGuiExe) {
    Write-Host "ERROR: wireguard.exe was not found." -ForegroundColor Red
    Write-Host "Install WireGuard with:  winget install WireGuard.WireGuard" -ForegroundColor Yellow
    exit 1
}

if (-not (Test-Path $script:ClientConfig)) {
    Write-Host "ERROR: Client config not found at $($script:ClientConfig)" -ForegroundColor Red
    Write-Host "Run .\scripts\windows\setup.ps1 first to provision the Vultr VPN server." -ForegroundColor Yellow
    exit 1
}

$state = Get-VpnState
$expectedIp = Get-ExpectedServerIp
if (-not $expectedIp) {
    Write-Host "ERROR: Could not determine the expected VPN server IP from .vpn\state.json or Terraform state." -ForegroundColor Red
    exit 1
}

# Check if already connected
$svc = Get-Service -Name $script:VpnServiceName -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running) {
    Write-Host "VPN tunnel '$($script:VpnTunnelName)' is already connected." -ForegroundColor Yellow
    Write-Host "Verifying current public IP and location..." -ForegroundColor Cyan
    $currentInfo = Get-PublicIpInfo -TimeoutSec 10
    Write-Host "Current: $(Format-IpInfo $currentInfo)"
    if ($currentInfo -and ($currentInfo.ip.Trim() -eq $expectedIp)) {
        Write-Host "VERIFIED: Traffic is routed through your Vultr server ($expectedIp)." -ForegroundColor Green
        exit 0
    } else {
        Write-Host "WARNING: Tunnel service is running, but public IP does not match expected server IP ($expectedIp)." -ForegroundColor Red
        exit 1
    }
}

# Capture pre-VPN IP and location for comparison
Write-Host ""
Write-Host "Checking public IP BEFORE connecting..." -ForegroundColor Cyan
$beforeInfo = Get-PublicIpInfo -TimeoutSec 10
Write-Host "Before VPN : $(Format-IpInfo $beforeInfo)"
if ($state) {
    Write-Host "Target VPN : $expectedIp  |  $($state.city), $($state.country) ($($state.region))"
} else {
    Write-Host "Target VPN : $expectedIp"
}

# If a stopped leftover service exists, remove it before reinstalling
if ($svc) {
    Write-Host "Cleaning up stopped leftover service '$($script:VpnServiceName)'..." -ForegroundColor DarkGray
    & $wgGuiExe /uninstalltunnelservice $script:VpnTunnelName | Out-Null
    Start-Sleep -Seconds 2
}

# Install and start the WireGuard tunnel service
Write-Host ""
Write-Host "Starting WireGuard tunnel '$($script:VpnTunnelName)'..." -ForegroundColor Cyan
& $wgGuiExe /installtunnelservice $script:ClientConfig
if ($LASTEXITCODE -ne 0) {
    throw "wireguard.exe /installtunnelservice failed with exit code $LASTEXITCODE."
}

# Wait for the service to reach Running state
$svcReady = $false
for ($i = 0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 1
    $svc = Get-Service -Name $script:VpnServiceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running) {
        $svcReady = $true
        break
    }
}
if (-not $svcReady) {
    throw "WireGuard tunnel service '$($script:VpnServiceName)' did not reach Running state."
}

# Wait & verify public IP switches to the Vultr server IP
# (A freshly booted Vultr server takes ~45-90s for apt-get + wg-quick@wg0 to finish.)
Write-Host "Verifying IP and location (waiting up to ${WaitSeconds}s for server bootstrap & handshake)..." -ForegroundColor Cyan
$deadline = (Get-Date).AddSeconds($WaitSeconds)
$afterInfo = $null
$verified = $false
$attempt = 0

while ((Get-Date) -lt $deadline) {
    $attempt++
    Start-Sleep -Seconds 5
    $afterInfo = Get-PublicIpInfo -TimeoutSec 6
    if ($afterInfo -and ($afterInfo.ip.Trim() -eq $expectedIp)) {
        $verified = $true
        break
    }
    $remaining = [math]::Max(0, [int]($deadline - (Get-Date)).TotalSeconds)
    if ($afterInfo) {
        Write-Host "  [attempt $attempt, ${remaining}s left] Current IP: $($afterInfo.ip) (waiting for $expectedIp)..." -ForegroundColor DarkGray
    } else {
        Write-Host "  [attempt $attempt, ${remaining}s left] Waiting for tunnel handshake / internet over VPN..." -ForegroundColor DarkGray
    }
}

Write-Host ""
if ($verified) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host " VPN CONNECTED & LOCATION VERIFIED!" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host " Before VPN : $(Format-IpInfo $beforeInfo)"
    Write-Host " After  VPN : $(Format-IpInfo $afterInfo)"
    Write-Host " Expected   : $expectedIp"
    Write-Host ""
    Write-Host " To disconnect       : .\scripts\windows\disconnect.ps1" -ForegroundColor Cyan
    Write-Host " To stop all billing : .\scripts\windows\disconnect.ps1  then  .\scripts\windows\teardown.ps1" -ForegroundColor Cyan
    Write-Host ""
    exit 0
} else {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host " WARNING: Could not verify VPN exit IP within ${WaitSeconds}s" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host " Expected IP : $expectedIp"
    Write-Host " Actual IP   : $(Format-IpInfo $afterInfo)"
    Write-Host ""
    Write-Host " Troubleshooting:" -ForegroundColor Yellow
    Write-Host "   - If the server was just created, bootstrap may still be running."
    Write-Host "     Re-run: .\scripts\windows\disconnect.ps1 ; .\scripts\windows\connect.ps1"
    Write-Host "   - Check your network/ISP does not block outbound UDP port $(if ($state) { $state.vpn_port } else { 51820 })."
    Write-Host "   - Inspect WireGuard logs in the WireGuard app if needed."
    Write-Host ""
    exit 1
}
