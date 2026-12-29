# Shared helpers for Vultr WireGuard VPN lifecycle scripts.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

Set-StrictMode -Version Latest

# Ensure TLS 1.2 is enabled on Windows PowerShell 5.1 (PS 7+ uses OS defaults)
if ($PSVersionTable.PSVersion.Major -lt 6) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
}

$script:VpnTunnelName   = "vultr-vpn"
$script:VpnServiceName  = "WireGuardTunnel`$$($script:VpnTunnelName)"
$script:RepoRoot        = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:TerraformDir    = Join-Path $script:RepoRoot "terraform"
$script:VpnDir          = Join-Path $script:RepoRoot ".vpn"
$script:ClientConfig    = Join-Path $script:VpnDir "$($script:VpnTunnelName).conf"
$script:StateFile       = Join-Path $script:VpnDir "state.json"
$script:TfVarsFile      = Join-Path $script:VpnDir "terraform.tfvars.json"
$script:TfStateFile     = Join-Path $script:TerraformDir "terraform.tfstate"

function Write-Utf8NoBomFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $normalized = $Content -replace "`r`n", "`n"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $normalized, $encoding)
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-IsAdministrator {
    param([string]$ScriptName = "this script")
    if (-not (Test-IsAdministrator)) {
        Write-Host ""
        Write-Host "ERROR: $ScriptName must be run as Administrator to manage the WireGuard tunnel service." -ForegroundColor Red
        Write-Host "Open PowerShell via 'Run as Administrator' and re-run the command." -ForegroundColor Yellow
        Write-Host ""
        exit 1
    }
}

function Get-WireGuardExePath {
    param([string]$ToolName = "wireguard.exe")
    $cmd = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $pf86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    $candidates = @(
        (Join-Path $env:ProgramFiles "WireGuard\$ToolName")
    )
    if ($pf86) {
        $candidates += (Join-Path $pf86 "WireGuard\$ToolName")
    }
    $candidates = @($candidates | Where-Object { $_ -and (Test-Path $_) })

    if ($candidates.Count -gt 0) {
        return $candidates[0]
    }
    return $null
}

function Assert-ToolAvailable {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$InstallHint
    )
    $found = Get-Command $Name -ErrorAction SilentlyContinue
    if (-not $found) {
        Write-Host "ERROR: Required tool '$Name' was not found in PATH." -ForegroundColor Red
        Write-Host "Install hint: $InstallHint" -ForegroundColor Yellow
        exit 1
    }
    return $found.Source
}

function Assert-VultrApiKey {
    if ([string]::IsNullOrWhiteSpace($env:VULTR_API_KEY)) {
        Write-Host ""
        Write-Host "ERROR: VULTR_API_KEY environment variable is not set." -ForegroundColor Red
        Write-Host 'Set it in PowerShell with:  $env:VULTR_API_KEY = "your-vultr-api-key"' -ForegroundColor Yellow
        Write-Host "See README.md for how to generate a key and whitelist your IP in Vultr." -ForegroundColor Yellow
        Write-Host ""
        exit 1
    }
}

function Invoke-VultrApi {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$TimeoutSec = 20
    )
    $headers = @{
        "Authorization" = "Bearer $($env:VULTR_API_KEY)"
        "Accept"        = "application/json"
    }
    $uri = "https://api.vultr.com/v2$Path"
    try {
        return Invoke-RestMethod -Uri $uri -Headers $headers -Method Get -TimeoutSec $TimeoutSec -ErrorAction Stop
    } catch {
        $statusCode = $null
        if ($_.Exception -and $_.Exception.PSObject.Properties["Response"] -and $_.Exception.Response) {
            $resp = $_.Exception.Response
            if ($resp.PSObject.Properties["StatusCode"] -and $null -ne $resp.StatusCode) {
                $statusCode = [int]$resp.StatusCode
            }
        }
        if ($statusCode -eq 401 -or $statusCode -eq 403) {
            throw "Vultr API authentication failed (HTTP $statusCode) for $Path. Verify VULTR_API_KEY and ensure your current public IP is whitelisted in Vultr Account -> API -> Access Control."
        }
        throw "Vultr API request failed for $Path`: $($_.Exception.Message)"
    }
}

function Get-VpnState {
    if (Test-Path $script:StateFile) {
        try {
            return (Get-Content -Path $script:StateFile -Raw -Encoding UTF8 | ConvertFrom-Json)
        } catch {
            Write-Warning "Could not parse $script:StateFile`: $($_.Exception.Message)"
        }
    }
    return $null
}

function Get-ExpectedServerIp {
    $state = Get-VpnState
    if ($state -and -not [string]::IsNullOrWhiteSpace($state.server_ip)) {
        return $state.server_ip.Trim()
    }
    if (Test-Path $script:TfStateFile) {
        $tf = Get-Command terraform -ErrorAction SilentlyContinue
        if ($tf) {
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                $out = & terraform "-chdir=$($script:TerraformDir)" output -raw server_ip 2>$null
                if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($out)) {
                    return ([string]$out).Trim()
                }
            } finally {
                $ErrorActionPreference = $prevEap
            }
        }
    }
    return $null
}

function Get-PublicIpInfo {
    param([int]$TimeoutSec = 10)

    # Primary service: ipinfo.io
    try {
        $res = Invoke-RestMethod -Uri "https://ipinfo.io/json" -TimeoutSec $TimeoutSec -ErrorAction Stop
        if ($res -and $res.ip) {
            return [PSCustomObject]@{
                ip      = [string]$res.ip
                city    = if ($res.PSObject.Properties["city"] -and $res.city) { [string]$res.city } else { "Unknown" }
                region  = if ($res.PSObject.Properties["region"] -and $res.region) { [string]$res.region } else { "Unknown" }
                country = if ($res.PSObject.Properties["country"] -and $res.country) { [string]$res.country } else { "Unknown" }
                org     = if ($res.PSObject.Properties["org"] -and $res.org) { [string]$res.org } else { "Unknown" }
                service = "ipinfo.io"
            }
        }
    } catch { }

    # Secondary fallback: ipapi.co
    try {
        $res = Invoke-RestMethod -Uri "https://ipapi.co/json/" -TimeoutSec $TimeoutSec -ErrorAction Stop
        if ($res -and $res.ip) {
            return [PSCustomObject]@{
                ip      = [string]$res.ip
                city    = if ($res.PSObject.Properties["city"] -and $res.city) { [string]$res.city } else { "Unknown" }
                region  = if ($res.PSObject.Properties["region"] -and $res.region) { [string]$res.region } else { "Unknown" }
                country = if ($res.PSObject.Properties["country_name"] -and $res.country_name) { [string]$res.country_name } else { "Unknown" }
                org     = if ($res.PSObject.Properties["org"] -and $res.org) { [string]$res.org } else { "Unknown" }
                service = "ipapi.co"
            }
        }
    } catch { }

    # Minimal fallback: ipwho.is
    try {
        $res = Invoke-RestMethod -Uri "https://ipwho.is/" -TimeoutSec $TimeoutSec -ErrorAction Stop
        if ($res -and $res.ip) {
            return [PSCustomObject]@{
                ip      = [string]$res.ip
                city    = if ($res.PSObject.Properties["city"] -and $res.city) { [string]$res.city } else { "Unknown" }
                region  = if ($res.PSObject.Properties["region"] -and $res.region) { [string]$res.region } else { "Unknown" }
                country = if ($res.PSObject.Properties["country"] -and $res.country) { [string]$res.country } else { "Unknown" }
                org     = if ($res.PSObject.Properties["connection"] -and $res.connection -and $res.connection.PSObject.Properties["isp"] -and $res.connection.isp) { [string]$res.connection.isp } else { "Unknown" }
                service = "ipwho.is"
            }
        }
    } catch { }

    return $null
}

function Format-IpInfo {
    param($Info)
    if (-not $Info) { return "(unable to determine public IP)" }
    return "$($Info.ip)  |  $($Info.city), $($Info.region), $($Info.country)  |  $($Info.org)  (via $($Info.service))"
}

function Get-VpnConnectionStatus {
    param([string]$ExpectedServerIp = "")

    $reasons = New-Object System.Collections.Generic.List[string]

    # Check 1: WireGuard Windows service
    $svc = Get-Service -Name $script:VpnServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        if ([string]$svc.Status -ne "Stopped") {
            $reasons.Add("WireGuard service '$($script:VpnServiceName)' is $($svc.Status)")
        }
    }

    # Check 2: WireGuard virtual network adapter
    $adapter = Get-NetAdapter -Name $script:VpnTunnelName -ErrorAction SilentlyContinue
    if ($adapter) {
        if ($adapter.Status -ne "Disabled") {
            $reasons.Add("Network adapter '$($script:VpnTunnelName)' is present (status: $($adapter.Status))")
        }
    }

    # Check 3: Live public IP matches provisioned VPN server IP (catches manual GUI import)
    $ipInfo = $null
    if (-not [string]::IsNullOrWhiteSpace($ExpectedServerIp)) {
        $ipInfo = Get-PublicIpInfo -TimeoutSec 6
        if ($ipInfo -and ($ipInfo.ip.Trim() -eq $ExpectedServerIp.Trim())) {
            $reasons.Add("Public IP ($($ipInfo.ip)) currently matches the VPN server IP ($ExpectedServerIp)")
        }
    }

    return [PSCustomObject]@{
        IsConnected = ($reasons.Count -gt 0)
        Reasons     = $reasons.ToArray()
        Service     = $svc
        Adapter     = $adapter
        IpInfo      = $ipInfo
    }
}

function Test-TerraformHasResources {
    if (-not (Test-Path $script:TfStateFile)) {
        return $false
    }
    try {
        $raw = Get-Content -Path $script:TfStateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw -and $raw.PSObject.Properties["resources"] -and $raw.resources -and @($raw.resources).Count -gt 0) {
            return $true
        }
    } catch {
        # If state exists and cannot be parsed, conservatively assume resources may exist.
        return $true
    }
    return $false
}

function Set-RestrictedFileAcl {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path $Path)) { return }
    try {
        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        & icacls.exe $Path /inheritance:r /grant:r "${currentUser}:(R,W)" "SYSTEM:(F)" "Administrators:(F)" | Out-Null
    } catch {
        Write-Warning "Could not tighten file permissions on $Path`: $($_.Exception.Message)"
    }
}
