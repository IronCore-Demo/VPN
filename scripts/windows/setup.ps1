<#
.SYNOPSIS
    Provisions a temporary WireGuard VPN server on Vultr using Terraform.

.DESCRIPTION
    1. Lists available Vultr regions (and cheapest in-stock compute plan per region).
    2. Prompts you to pick a region (or accepts -Region non-interactively).
    3. Generates fresh ephemeral WireGuard keypairs locally.
    4. Runs 'terraform init' and 'terraform apply' to create the Vultr server + firewall.
    5. Writes the client config to .vpn\vultr-vpn.conf and metadata to .vpn\state.json.

.PARAMETER Region
    Optional Vultr region ID (e.g., ewr, lax, fra, sgp). If omitted, shows an interactive menu.

.PARAMETER Plan
    Optional Vultr plan ID (e.g., vc2-1c-1gb). If omitted, picks the cheapest available vc2 plan in the chosen region.

.PARAMETER VpnPort
    Optional UDP port for WireGuard (default: 51820).

.PARAMETER Label
    Optional label/hostname prefix for the Vultr instance (default: personal-vpn).

.PARAMETER ListRegions
    Only list available Vultr regions and exit without creating anything.

.PARAMETER AutoConnect
    Automatically invoke connect.ps1 after provisioning finishes (requires Administrator).
#>
[CmdletBinding()]
param(
    [string]$Region,
    [string]$Plan,
    [int]$VpnPort = 51820,
    [string]$Label = "personal-vpn",
    [switch]$ListRegions,
    [switch]$AutoConnect
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

# --- Preflight checks ---
Assert-ToolAvailable -Name "terraform" -InstallHint "winget install Hashicorp.Terraform" | Out-Null
$wgExe = Get-WireGuardExePath -ToolName "wg.exe"
if (-not $wgExe) {
    Write-Host "ERROR: WireGuard CLI (wg.exe) was not found." -ForegroundColor Red
    Write-Host "Install WireGuard with:  winget install WireGuard.WireGuard" -ForegroundColor Yellow
    exit 1
}
Assert-VultrApiKey

# Prevent accidentally overwriting an already active deployment
if (-not $ListRegions -and (Test-TerraformHasResources)) {
    $existingIp = Get-ExpectedServerIp
    Write-Host ""
    Write-Host "ERROR: A Vultr VPN server is already provisioned in Terraform state." -ForegroundColor Red
    if ($existingIp) {
        Write-Host "Existing server IP: $existingIp" -ForegroundColor Yellow
    }
    Write-Host "Run .\scripts\windows\teardown.ps1 first (after disconnecting) to avoid duplicate billing or orphaned servers." -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

# --- Query live Vultr regions and plans ---
Write-Host ""
Write-Host "Fetching available Vultr regions and plans..." -ForegroundColor Cyan
$regionsResp = Invoke-VultrApi -Path "/regions?per_page=100"
$plansResp   = Invoke-VultrApi -Path "/plans?per_page=500"

$allPlans = @($plansResp.plans)
if ($allPlans.Count -eq 0) {
    throw "Vultr returned no compute plans."
}

# Build lookup of cheapest available plan per region
$regionRows = @()
foreach ($r in ($regionsResp.regions | Sort-Object continent, country, city)) {
    if (-not [string]::IsNullOrWhiteSpace($Plan)) {
        $match = $allPlans | Where-Object { $_.id -eq $Plan -and ($_.locations -contains $r.id) } | Select-Object -First 1
        if ($match) {
            $regionRows += [PSCustomObject]@{
                id           = $r.id
                city         = $r.city
                country      = $r.country
                continent    = $r.continent
                plan_id      = $match.id
                monthly_cost = [double]$match.monthly_cost
                hourly_est   = [math]::Round(([double]$match.monthly_cost / 672.0), 4)
            }
        }
    } else {
        # Prefer standard vc2 plans (cheapest hourly cost for a personal VPN)
        $available = @(
            $allPlans |
            Where-Object { $_.type -eq "vc2" -and ($_.locations -contains $r.id) } |
            Sort-Object { [double]$_.monthly_cost }, { $_.ram }
        )
        if ($available.Count -gt 0) {
            $cheapest = $available[0]
            $regionRows += [PSCustomObject]@{
                id           = $r.id
                city         = $r.city
                country      = $r.country
                continent    = $r.continent
                plan_id      = $cheapest.id
                monthly_cost = [double]$cheapest.monthly_cost
                hourly_est   = [math]::Round(([double]$cheapest.monthly_cost / 672.0), 4)
            }
        }
    }
}

if ($regionRows.Count -eq 0) {
    if ($Plan) {
        throw "No Vultr regions currently have plan '$Plan' available."
    }
    throw "No Vultr regions with available vc2 plans were returned."
}

function Show-RegionsTable {
    param($Rows)
    Write-Host ""
    Write-Host ("{0,4}  {1,-6}  {2,-20}  {3,-8}  {4,-16}  {5,-14}  {6}" -f "#", "ID", "City", "Country", "Continent", "Default Plan", "Est. Cost") -ForegroundColor Green
    Write-Host ("{0,4}  {1,-6}  {2,-20}  {3,-8}  {4,-16}  {5,-14}  {6}" -f "---", "----", "--------------------", "-------", "---------------", "-------------", "------------------------")
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $row = $Rows[$i]
        $costStr = ("`${0:N2}/mo (~`${1:N4}/hr)" -f $row.monthly_cost, $row.hourly_est)
        Write-Host ("{0,4}  {1,-6}  {2,-20}  {3,-8}  {4,-16}  {5,-14}  {6}" -f ($i + 1), $row.id, $row.city, $row.country, $row.continent, $row.plan_id, $costStr)
    }
    Write-Host ""
}

if ($ListRegions) {
    Show-RegionsTable -Rows $regionRows
    exit 0
}

# --- Select region ---
$selected = $null
if (-not [string]::IsNullOrWhiteSpace($Region)) {
    $selected = $regionRows | Where-Object { $_.id -eq $Region.Trim().ToLower() } | Select-Object -First 1
    if (-not $selected) {
        Write-Host "ERROR: Region '$Region' is not available with the requested plan." -ForegroundColor Red
        Show-RegionsTable -Rows $regionRows
        exit 1
    }
} else {
    Show-RegionsTable -Rows $regionRows
    while (-not $selected) {
        $choice = Read-Host "Select a region by number (1-$($regionRows.Count)) or ID (e.g. ewr), or 'q' to quit"
        if ([string]::IsNullOrWhiteSpace($choice)) { continue }
        $choice = $choice.Trim()
        if ($choice -eq "q" -or $choice -eq "Q") {
            Write-Host "Setup cancelled." -ForegroundColor Yellow
            exit 0
        }
        $num = 0
        if ([int]::TryParse($choice, [ref]$num) -and $num -ge 1 -and $num -le $regionRows.Count) {
            $selected = $regionRows[$num - 1]
        } else {
            $selected = $regionRows | Where-Object { $_.id -eq $choice.ToLower() } | Select-Object -First 1
            if (-not $selected) {
                Write-Host "Invalid selection '$choice'. Enter a number 1-$($regionRows.Count) or a region ID from the table." -ForegroundColor Yellow
            }
        }
    }
}

# Double-check live region availability for the selected plan right before provisioning
Write-Host ""
Write-Host "Verifying live availability in $($selected.city), $($selected.country) ($($selected.id)) for plan $($selected.plan_id)..." -ForegroundColor Cyan
$availResp = Invoke-VultrApi -Path "/regions/$($selected.id)/availability"
if ($availResp.available_plans -notcontains $selected.plan_id) {
    throw "Plan '$($selected.plan_id)' is no longer available in region '$($selected.id)'. Re-run setup.ps1 to pick another region or pass -Plan."
}

Write-Host ""
Write-Host "Selected region : $($selected.city), $($selected.country) [$($selected.id)]" -ForegroundColor White
Write-Host "Selected plan   : $($selected.plan_id) (~`$$('{0:N4}' -f $selected.hourly_est)/hr, max `$$('{0:N2}' -f $selected.monthly_cost)/mo)" -ForegroundColor White
Write-Host "WireGuard port  : UDP $VpnPort" -ForegroundColor White
Write-Host ""

# --- Generate ephemeral WireGuard keypairs ---
Write-Host "Generating fresh ephemeral WireGuard keypairs..." -ForegroundColor Cyan
$serverPrivateKey = (& $wgExe genkey).Trim()
$serverPublicKey  = ($serverPrivateKey | & $wgExe pubkey).Trim()
$clientPrivateKey = (& $wgExe genkey).Trim()
$clientPublicKey  = ($clientPrivateKey | & $wgExe pubkey).Trim()

if (-not $serverPrivateKey -or -not $serverPublicKey -or -not $clientPrivateKey -or -not $clientPublicKey) {
    throw "Failed to generate WireGuard keypairs using $wgExe."
}

if (-not (Test-Path $script:VpnDir)) {
    New-Item -ItemType Directory -Path $script:VpnDir -Force | Out-Null
}

# Save Terraform variables file (gitignored, used again by teardown.ps1)
$tfVars = [ordered]@{
    region             = $selected.id
    plan               = $selected.plan_id
    label              = $Label
    vpn_port           = $VpnPort
    server_private_key = $serverPrivateKey
    client_public_key  = $clientPublicKey
}
Write-Utf8NoBomFile -Path $script:TfVarsFile -Content ($tfVars | ConvertTo-Json -Depth 4)
Set-RestrictedFileAcl -Path $script:TfVarsFile

# --- Provision via Terraform ---
Write-Host "Initializing Terraform..." -ForegroundColor Cyan
& terraform "-chdir=$($script:TerraformDir)" init -input=false
if ($LASTEXITCODE -ne 0) {
    throw "terraform init failed with exit code $LASTEXITCODE."
}

Write-Host ""
Write-Host "Provisioning Vultr server in $($selected.city) ($($selected.id))..." -ForegroundColor Cyan
& terraform "-chdir=$($script:TerraformDir)" apply -auto-approve -input=false "-var-file=$($script:TfVarsFile)"
if ($LASTEXITCODE -ne 0) {
    throw "terraform apply failed with exit code $LASTEXITCODE. Check the output above. If partial resources were created, run .\scripts\windows\teardown.ps1 to clean up and stop billing."
}

# Read Terraform outputs
$serverIp   = (& terraform "-chdir=$($script:TerraformDir)" output -raw server_ip).Trim()
$serverIpv6 = (& terraform "-chdir=$($script:TerraformDir)" output -raw server_ipv6).Trim()
$instanceId = (& terraform "-chdir=$($script:TerraformDir)" output -raw instance_id).Trim()

if ([string]::IsNullOrWhiteSpace($serverIp)) {
    throw "Terraform did not return a valid server_ip output."
}

# --- Write WireGuard client config (UTF-8 without BOM) ---
$clientConfigContent = @"
[Interface]
PrivateKey = $clientPrivateKey
Address = 10.66.66.2/32, fd42:42:42::2/128
DNS = 1.1.1.1, 1.0.0.1

[Peer]
PublicKey = $serverPublicKey
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = ${serverIp}:$VpnPort
PersistentKeepalive = 25
"@
Write-Utf8NoBomFile -Path $script:ClientConfig -Content $clientConfigContent
Set-RestrictedFileAcl -Path $script:ClientConfig

# Save deployment metadata
$state = [ordered]@{
    instance_id  = $instanceId
    server_ip    = $serverIp
    server_ipv6  = $serverIpv6
    region       = $selected.id
    city         = $selected.city
    country      = $selected.country
    plan         = $selected.plan_id
    monthly_cost = $selected.monthly_cost
    hourly_est   = $selected.hourly_est
    vpn_port     = $VpnPort
    created_utc  = (Get-Date).ToUniversalTime().ToString("o")
}
Write-Utf8NoBomFile -Path $script:StateFile -Content ($state | ConvertTo-Json -Depth 4)

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " VPN server provisioned successfully!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host " Instance ID   : $instanceId"
Write-Host " Server IP     : $serverIp"
Write-Host " Region        : $($selected.city), $($selected.country) ($($selected.id))"
Write-Host " Plan          : $($selected.plan_id) (~`$$('{0:N4}' -f $selected.hourly_est)/hr)"
Write-Host " Client Config : $($script:ClientConfig)"
Write-Host ""
Write-Host " NOTE: The server is now BILLING hourly on Vultr." -ForegroundColor Yellow
Write-Host "       Cloud-init takes ~45-90 seconds to finish installing WireGuard." -ForegroundColor Yellow
Write-Host ""
Write-Host " Next steps:" -ForegroundColor Cyan
Write-Host "   1. Connect & verify (Run as Admin) : .\scripts\windows\connect.ps1"
Write-Host "   2. Disconnect       (Run as Admin) : .\scripts\windows\disconnect.ps1"
Write-Host "   3. Destroy & stop billing          : .\scripts\windows\teardown.ps1"
Write-Host ""

if ($AutoConnect) {
    & (Join-Path $PSScriptRoot "connect.ps1")
}
