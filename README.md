# On-Demand Vultr WireGuard VPN (Windows)

> **macOS users:** Please read the macOS version of this guide in [`README.mac.md`](README.mac.md).
>
> **Repository:** https://github.com/IronCore-Demo/VPN.git

Spin up a private, single-user WireGuard VPN server on **Vultr** in any available region when you need it, verify your new IP/location, disconnect cleanly, and **destroy everything** when you're done so you stop paying immediately.

## How It Works

```
setup.ps1  ──► Lists live Vultr regions & cheapest available vc2 plan
           ──► Generates fresh ephemeral WireGuard keys locally (.vpn/)
           ──► Runs Terraform: firewall (UDP 51820 only) + startup script + Ubuntu 24.04 server
           ──► Writes .vpn/vultr-vpn.conf

connect.ps1    (Admin) ──► Installs & starts WireGuard tunnel service
                       ──► Verifies public IP & location changed to the Vultr server

disconnect.ps1 (Admin) ──► Stops & uninstalls WireGuard tunnel service
                       ──► Verifies public IP reverted to normal

teardown.ps1           ──► BLOCKS if you are still connected to the VPN
                       ──► Runs terraform destroy (deletes server, firewall, startup script)
                       ──► Deletes local .vpn/ keys & config  →  Billing stops!
```

### Repository Structure

```
.
├── .gitignore
├── .gitattributes
├── README.md
├── README.mac.md             # macOS guide
├── terraform/
│   ├── versions.tf           # Terraform & vultr/vultr provider (~> 2.34.0)
│   ├── variables.tf          # Inputs (region, plan, port, ephemeral keys, optional SSH)
│   ├── main.tf               # Firewall group/rules, startup script, Vultr instance
│   ├── outputs.tf            # instance_id, server_ip, server_ipv6, region, plan
│   └── bootstrap.sh.tftpl    # Installs WireGuard, IP forwarding, IPv4/IPv6 NAT, starts wg0
└── scripts/
    ├── windows/
    │   ├── common.ps1        # Shared helpers (Vultr API, IP lookup, connection guard)
    │   ├── setup.ps1         # Region picker, keygen, terraform apply, client config
    │   ├── connect.ps1       # Connect via WireGuard service & verify IP/location
    │   ├── disconnect.ps1    # Disconnect WireGuard service & verify IP reverted
    │   └── teardown.ps1      # Safety-guarded terraform destroy + local cleanup
    └── mac/
        ├── common.sh         # Shared macOS helpers (see README.mac.md)
        ├── setup.sh
        ├── connect.sh
        ├── disconnect.sh
        └── teardown.sh
```

---

## 1. Prerequisites & Tool Installation (Windows)

Open **PowerShell** and install any missing tools with `winget` (built into Windows 10/11).

### 1.1 Install Git

```powershell
winget install --id Git.Git -e --source winget
```

### 1.2 Install Terraform

```powershell
winget install --id Hashicorp.Terraform -e --source winget
```

*(Alternative: download the Windows amd64 zip from https://developer.hashicorp.com/terraform/install and add `terraform.exe` to your `PATH`.)*

### 1.3 Install WireGuard for Windows

Required for `wg.exe` (key generation) and `wireguard.exe` (VPN tunnel service):

```powershell
winget install --id WireGuard.WireGuard -e --source winget
```

*(Alternative: download from https://www.wireguard.com/install/.)*

### 1.4 Verify Installations

**Close and reopen PowerShell** so `PATH` updates take effect, then run:

```powershell
git --version
terraform version
Test-Path "C:\Program Files\WireGuard\wireguard.exe"
Test-Path "C:\Program Files\WireGuard\wg.exe"
```

All four should succeed (`True` for the WireGuard paths).

---

## 2. Clone the Repository

```powershell
git clone https://github.com/IronCore-Demo/VPN.git
cd VPN
```

*(Clone URL: `https://github.com/IronCore-Demo/VPN.git`.)*

### PowerShell Execution Policy (if blocked)

If Windows blocks running local `.ps1` scripts, allow locally created scripts for your user:

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

---

## 3. Vultr Account & API Key Setup

1. Create or log into your Vultr account at https://my.vultr.com/ and ensure billing/credit is configured.
2. Go to **Account** → **API** (https://my.vultr.com/settings/#settingsapi).
3. Click **Enable API**.
4. **Copy your Personal Access Token (API Key)** and store it safely.
5. **IMPORTANT — Access Control (IP Whitelist):**
   Under **Access Control**, add your current public IPv4 address (or `/0` only if you understand the risk — adding your specific IP `/32` is strongly recommended).
   > If you skip this step, Vultr will reject API calls with `HTTP 401` / `HTTP 403`.
   > You can check your current IP with: `Invoke-RestMethod https://ipinfo.io/ip`

### Set `VULTR_API_KEY` in PowerShell

**Option A — Current PowerShell session only (recommended):**

```powershell
$env:VULTR_API_KEY = "YOUR_VULTR_API_KEY"
```

**Option B — Persist for your Windows user account:**

```powershell
[Environment]::SetEnvironmentVariable("VULTR_API_KEY", "YOUR_VULTR_API_KEY", "User")
```

*(Reopen PowerShell after Option B. Never commit your API key into any file in the repo.)*

---

## 4. Full Lifecycle Usage

> **Admin note:** `connect.ps1` and `disconnect.ps1` manage the WireGuard Windows service, so they must be run in a PowerShell window opened via **Run as Administrator**. `setup.ps1` and `teardown.ps1` can run in a normal or Administrator PowerShell window.

### Step 1: Set Up the VPN Server

Run the interactive setup script:

```powershell
.\scripts\windows\setup.ps1
```

What it does:
- Queries Vultr's live API for **available regions** and displays a table with region ID, city, country, continent, cheapest in-stock `vc2` plan, and estimated hourly/monthly cost.
- Prompts you to pick a region by **number** (e.g. `1`) or **ID** (e.g. `ewr`, `lax`, `fra`, `sgp`, `nrt`).
- Re-checks live plan availability in that region.
- Generates fresh ephemeral server & client WireGuard keypairs locally.
- Runs `terraform init` and `terraform apply` to create:
  - A Vultr Firewall Group allowing **only WireGuard UDP port `51820`** (IPv4 & IPv6)
  - A temporary boot startup script installing WireGuard + IPv4/IPv6 NAT masquerading
  - An **Ubuntu 24.04 LTS x64** instance with IPv6 enabled and paid add-ons disabled (`backups = disabled`, `ddos_protection = false`)
- Writes the client WireGuard config to `.vpn\vultr-vpn.conf` (UTF-8 without BOM, restricted file ACL).

Useful flags:

```powershell
# Just preview available regions without creating anything
.\scripts\windows\setup.ps1 -ListRegions

# Non-interactive setup in a specific region
.\scripts\windows\setup.ps1 -Region ewr

# Choose a specific Vultr plan or UDP port
.\scripts\windows\setup.ps1 -Region fra -Plan vc2-1c-1gb -VpnPort 51820

# Provision and immediately connect + verify (run PowerShell as Administrator)
.\scripts\windows\setup.ps1 -Region sgp -AutoConnect
```

> Billing starts as soon as the server is created. Cloud-init takes ~45–90 seconds after `terraform apply` finishes to install WireGuard and start `wg0`.

---

### Step 2: Connect & Verify Location *(Run as Administrator)*

> **Important:** You **must** run `connect.ps1` from a PowerShell window opened with **"Run as administrator"** (WireGuard requires administrator privileges to install and start the Windows tunnel service).
>
> 1. Press the **Windows** key and type `PowerShell`.
> 2. Right-click **Windows PowerShell** and select **Run as administrator**.
> 3. Navigate to the repo folder (`cd C:\path\to\VPN`), then run:

```powershell
.\scripts\windows\connect.ps1
```

What it does:
1. Checks your **before-VPN** public IP and location (via `ipinfo.io`, with fallbacks to `ipapi.co` and `ipwho.is`).
2. Installs and starts the `WireGuardTunnel$vultr-vpn` Windows service using `.vpn\vultr-vpn.conf`.
3. Polls the IP geolocation service (up to 180 seconds by default, automatically waiting out first-boot server setup) until your public IP matches the Vultr server IP.
4. Prints a clear **Before vs After** report showing IP, city, region, country, and ISP/ASN.

You can also verify manually in a browser or PowerShell at any time:

```powershell
Invoke-RestMethod https://ipinfo.io/json
```

Optional flag:

```powershell
# Wait longer on slow networks or regions
.\scripts\windows\connect.ps1 -WaitSeconds 240
```

---

### Step 3: Disconnect *(Run as Administrator)*

> **Important:** Run `disconnect.ps1` from a PowerShell window opened with **"Run as administrator"** (the same elevated window you used for `connect.ps1`).

```powershell
.\scripts\windows\disconnect.ps1
```

What it does:
1. Stops and uninstalls the `WireGuardTunnel$vultr-vpn` Windows service.
2. Waits until the tunnel service and virtual adapter are removed.
3. Verifies your public IP is no longer the Vultr server IP.

> **Important:** Disconnecting does **NOT** stop Vultr billing! Proceed to Step 4 when you are done using the VPN.

---

### Step 4: Tear Down Server & Stop Billing

```powershell
.\scripts\windows\teardown.ps1
```

**Built-in safety guard:** `teardown.ps1` **refuses to run** if you are still connected to the VPN. It checks:
1. Whether the `WireGuardTunnel$vultr-vpn` Windows service is running or pending.
2. Whether the `vultr-vpn` network adapter is active.
3. Whether your current public IP matches the provisioned Vultr server IP (catches cases where you manually imported `.vpn\vultr-vpn.conf` into the WireGuard GUI).

If disconnected:
- Prompts you to type `yes` to confirm (or pass `-Force` to skip the prompt — `-Force` does **not** bypass the active VPN safety guard).
- Runs `terraform destroy` to delete the Vultr instance, firewall group & rules, and startup script.
- Deletes the entire local `.vpn\` folder (ephemeral keys, client config, and state metadata).

```powershell
# Non-interactive teardown (still blocks if connected to VPN!)
.\scripts\windows\teardown.ps1 -Force
```

> **Note:** Simply shutting down / stopping a Vultr server in the web console **still bills you**. Only destroying the server (`teardown.ps1`) stops billing.

---

## 5. Quick Reference

| Action | Command | Admin Required? | Billing Effect |
| --- | --- | --- | --- |
| List available regions | `.\scripts\windows\setup.ps1 -ListRegions` | No | None |
| Create VPN server | `.\scripts\windows\setup.ps1` | No | **Starts** hourly billing |
| Connect & verify IP | `.\scripts\windows\connect.ps1` | **Yes** | Continues billing |
| Disconnect tunnel | `.\scripts\windows\disconnect.ps1` | **Yes** | **Still billing!** |
| Destroy server & keys | `.\scripts\windows\teardown.ps1` | No | **Stops** billing |

---

## 6. Cost Notes

- Vultr bills Cloud Compute instances **hourly** (capped at the monthly rate shown by `setup.ps1`).
- The default cheapest `vc2` plans are typically **$2.50–$6.00/month** (~**$0.004–$0.009/hour**), so a few hours of VPN use costs pennies.
- Paid add-ons (automatic backups, DDoS protection) are explicitly disabled in `terraform/main.tf`.
- Always run `.\scripts\windows\teardown.ps1` when finished and confirm zero active instances at https://my.vultr.com/ if you ever hit an error during destroy.

---

## 7. Security Notes

- `.gitignore` excludes `terraform/*.tfstate*`, `terraform/.terraform/`, `terraform/*.tfvars*`, and `.vpn/` (WireGuard private keys & client config). **Never force-add these files to git.**
- Fresh WireGuard keypairs are generated on every `setup.ps1` run and deleted on `teardown.ps1`.
- The Vultr firewall exposes **only UDP `51820`** (SSH port 22 is closed by default). To temporarily enable SSH for debugging, set `enable_ssh = true` and `ssh_allowed_cidr = "<YOUR_IP>/32"` in Terraform variables.
- Local `.vpn\vultr-vpn.conf` and `.vpn\terraform.tfvars.json` permissions are restricted to your Windows user, `SYSTEM`, and `Administrators`.
- Both IPv4 (`10.66.66.0/24`) and IPv6 (`fd42:42:42::/64`) traffic are routed through the tunnel with NAT masquerading to prevent IPv6 leaks, and DNS is set to `1.1.1.1, 1.0.0.1`.

---

## 8. Troubleshooting

- **`HTTP 401` / `HTTP 403` from Vultr API:**
  Check that `$env:VULTR_API_KEY` is set and that your current public IPv4 address is allowed under **Vultr Account → API → Access Control**.
- **`connect.ps1` times out waiting for IP match:**
  - Fresh servers take ~45–90s to run `apt-get install wireguard` and start `wg0`. Try running `.\scripts\windows\disconnect.ps1` then `.\scripts\windows\connect.ps1` again.
  - Check that your local network/firewall does not block outbound UDP `51820` (try `-VpnPort 443` or `-VpnPort 53` on next setup if needed).
- **`teardown.ps1` says you are still connected:**
  Run `.\scripts\windows\disconnect.ps1` in an Administrator PowerShell window. If you manually imported `.vpn\vultr-vpn.conf` in the WireGuard desktop app, deactivate it there as well.
- **`setup.ps1` fails partway through `terraform apply`:**
  Run `.\scripts\windows\teardown.ps1` to clean up any partially created resources, and double-check https://my.vultr.com/ to make sure no server remains running.
- **Lost local `terraform.tfstate`:**
  If you ever delete `terraform/terraform.tfstate` while a server is running, Terraform won't know about it — delete the server, firewall group, and startup script manually in the Vultr console to stop billing.
