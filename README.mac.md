# On-Demand Vultr WireGuard VPN — macOS Guide

Spin up a private, single-user WireGuard VPN server on **Vultr** in any available region from macOS, verify your new IP/location, disconnect cleanly, and **destroy everything** when you're done so you stop paying immediately.

> These macOS scripts reuse the shared Terraform configuration in [`terraform/`](terraform/). Windows users should follow the main [`README.md`](README.md).

## How It Works

```
./scripts/mac/setup.sh      ──► Lists live Vultr regions & cheapest available vc2 plan
                            ──► Generates fresh ephemeral WireGuard keys locally (.vpn/)
                            ──► Runs Terraform: firewall (UDP 51820 only) + startup script + Ubuntu 24.04 server
                            ──► Writes .vpn/vultr-vpn.conf (chmod 600)

./scripts/mac/connect.sh    ──► Starts WireGuard tunnel via sudo wg-quick up
                            ──► Verifies public IP & location changed to the Vultr server

./scripts/mac/disconnect.sh ──► Stops WireGuard tunnel via sudo wg-quick down
                            ──► Verifies public IP reverted to normal

./scripts/mac/teardown.sh   ──► BLOCKS if you are still connected to the VPN
                            ──► Runs terraform destroy (deletes server, firewall, startup script)
                            ──► Deletes local .vpn/ keys & config  →  Billing stops!
```

### Layout

```
.
├── README.md                   # Windows guide
├── README.mac.md               # This macOS guide
├── terraform/                  # Shared Terraform module (used by both macOS & Windows)
└── scripts/
    ├── windows/                # Windows PowerShell scripts (see README.md)
    └── mac/
        ├── common.sh           # Shared helpers (Vultr API, IP lookup, connection guard)
        ├── setup.sh            # Region picker, keygen, terraform apply, client config
        ├── connect.sh          # Connect via wg-quick & verify IP/location
        ├── disconnect.sh       # Disconnect wg-quick & verify IP reverted
        └── teardown.sh         # Safety-guarded terraform destroy + local cleanup
```

---

## 1. Prerequisites & Tool Installation (macOS)

### 1.1 Install Homebrew (if not installed)

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

*(On Apple Silicon Macs, follow Homebrew's printed instruction to add `/opt/homebrew/bin` to your shell profile.)*

### 1.2 Install Git, Terraform, WireGuard Tools, Bash, and `jq`

```bash
brew install git jq wireguard-tools bash
brew tap hashicorp/tap
brew install hashicorp/tap/terraform
```

> **Why `bash`?** macOS ships Bash 3.2, and `wg-quick` requires Bash 4+. Installing `bash` via Homebrew ensures `wg-quick` works smoothly. (The scripts in `scripts/mac/` themselves are written to be compatible with both Bash 3.2 and Bash 5+.)

### 1.3 Verify Installations

```bash
git --version
terraform version
wg --version
which wg-quick
jq --version
```

---

## 2. Clone the Repository & Make Scripts Executable

```bash
git clone https://github.com/IronCore-Demo/VPN.git
cd VPN
chmod +x scripts/mac/*.sh
```

*(Clone URL: `https://github.com/IronCore-Demo/VPN.git`.)*

---

## 3. Vultr Account & API Key Setup

1. Create or log into your Vultr account at https://my.vultr.com/ and ensure billing/credit is configured.
2. Go to **Account** → **API** (https://my.vultr.com/settings/#settingsapi).
3. Click **Enable API**.
4. **Copy your Personal Access Token (API Key)** and store it safely.
5. **IMPORTANT — Access Control (IP Whitelist):**
   Under **Access Control**, add your current public IPv4 address (`/32`).
   > If you skip this step, Vultr will reject API calls with `HTTP 401` / `HTTP 403`.
   > You can check your current IP with: `curl -s https://ipinfo.io/ip`

### Export `VULTR_API_KEY`

**Option A — Current Terminal session only (recommended):**

```bash
export VULTR_API_KEY="YOUR_VULTR_API_KEY"
```

**Option B — Persist in `~/.zshrc` (macOS default shell):**

```bash
echo 'export VULTR_API_KEY="YOUR_VULTR_API_KEY"' >> ~/.zshrc
source ~/.zshrc
```

*(Never commit your API key into any file in the repo.)*

---

## 4. Full Lifecycle Usage

Run all commands below from the **repository root** (`VPN/`).

> **Why you don't need `sudo ./scripts/mac/...`:** `connect.sh` and `disconnect.sh` call `sudo` internally *only* for `wg-quick`, so Terraform state and `.vpn/` files stay owned by your normal user account.

### Step 1: Set Up the VPN Server

```bash
./scripts/mac/setup.sh
```

What it does:
- Queries Vultr's live API for **available regions** and prints a table with region ID, city, country, continent, cheapest available `vc2` plan, and estimated hourly/monthly cost.
- Prompts you to pick a region by **number** (e.g. `1`) or **ID** (e.g. `ewr`, `lax`, `fra`, `sgp`, `nrt`).
- Re-checks live plan availability in that region.
- Generates fresh ephemeral WireGuard keypairs locally.
- Runs `terraform init` and `terraform apply` using `terraform/`.
- Writes `.vpn/vultr-vpn.conf` and `.vpn/state.json` with `chmod 600`.

Useful flags:

```bash
# Preview available regions without creating anything
./scripts/mac/setup.sh --list-regions

# Non-interactive setup in a specific region
./scripts/mac/setup.sh --region ewr

# Choose a specific Vultr plan or UDP port
./scripts/mac/setup.sh --region fra --plan vc2-1c-1gb --port 51820

# Provision and immediately connect + verify
./scripts/mac/setup.sh --region sgp --auto-connect
```

> Billing starts as soon as the server is created. First-boot WireGuard setup takes ~45–90 seconds after `terraform apply` finishes.

---

### Step 2: Connect & Verify Location

```bash
./scripts/mac/connect.sh
```

What it does:
1. Captures your **before-VPN** public IP and location (`ipinfo.io`, with fallbacks to `ipapi.co` and `ipwho.is`).
2. Runs `sudo env "PATH=$PATH" wg-quick up .vpn/vultr-vpn.conf` (preserving Homebrew `PATH` so `wg-quick` finds `bash` and `wg`).
3. Polls the IP geolocation service (up to 180s by default) until your exit IP matches the Vultr server IP.
4. Prints a **Before vs After** report showing IP, city, region, country, and ISP/ASN.

Optional flag:

```bash
./scripts/mac/connect.sh --wait-seconds 240
```

You can also check manually at any time:

```bash
curl -s https://ipinfo.io/json | jq
sudo wg show
```

---

### Step 3: Disconnect

```bash
./scripts/mac/disconnect.sh
```

What it does:
1. Runs `sudo env "PATH=$PATH" wg-quick down .vpn/vultr-vpn.conf`.
2. Checks that your public IP is no longer the Vultr server IP (skip with `--skip-verify`).
3. Reminds you that the Vultr server is still running and billing until you tear it down.

---

### Step 4: Tear Down Server & Stop Billing

```bash
./scripts/mac/teardown.sh
```

**Built-in safety guard:** `teardown.sh` **refuses to run** if you are still connected to the VPN. It checks:
1. Whether `/var/run/wireguard/vultr-vpn.name` (and its `utun` interface) exists.
2. Whether `scutil --nc list` reports a connected macOS VPN matching `vultr-vpn` (catches manual import into the WireGuard App Store app).
3. Whether your current public IP matches the provisioned Vultr server IP.

If disconnected:
- Prompts you to type `yes` to confirm (or pass `--force` — `--force` does **not** bypass the active VPN safety guard).
- Runs `terraform destroy` to delete the Vultr instance, firewall group & rules, and startup script.
- Deletes the local `.vpn/` folder (ephemeral keys, client config, and state metadata).

```bash
# Non-interactive teardown (still blocks if connected!)
./scripts/mac/teardown.sh --force
```

> **Note:** Simply stopping/shutting down a server in the Vultr dashboard **still bills you**. Only destroying it (`teardown.sh`) stops billing.

---

## 5. Quick Reference

| Action | Command | Prompts for `sudo`? | Billing Effect |
| --- | --- | --- | --- |
| List available regions | `./scripts/mac/setup.sh --list-regions` | No | None |
| Create VPN server | `./scripts/mac/setup.sh` | No | **Starts** hourly billing |
| Connect & verify IP | `./scripts/mac/connect.sh` | Yes (`wg-quick`) | Continues billing |
| Disconnect tunnel | `./scripts/mac/disconnect.sh` | Yes (`wg-quick`) | **Still billing!** |
| Destroy server & keys | `./scripts/mac/teardown.sh` | No | **Stops** billing |

---

## 6. Cost & Security Notes

- Vultr bills Cloud Compute instances **hourly** (capped at the monthly rate shown by `setup.sh`), typically **$2.50–$6.00/mo** (~**$0.004–$0.009/hr**).
- Paid add-ons (backups, DDoS protection) are disabled in `terraform/main.tf`.
- Fresh WireGuard keypairs are generated on every `setup.sh` run, saved with `chmod 600` in `.vpn/` (gitignored), and deleted on `teardown.sh`.
- The Vultr firewall exposes **only UDP `51820`** (SSH port 22 is closed by default).
- Both IPv4 and IPv6 traffic are routed through the tunnel with NAT masquerading to prevent IPv6 leaks, and DNS is set to `1.1.1.1, 1.0.0.1`.

---

## 7. Troubleshooting

- **`wg-quick` complains about bash version (`declare: -A: invalid option`):**
  Run `brew install bash`, open a new Terminal, and confirm `/opt/homebrew/bin/bash` (or `/usr/local/bin/bash`) exists.
- **`HTTP 401` / `HTTP 403` from Vultr API:**
  Confirm `$VULTR_API_KEY` is exported and your current public IPv4 is whitelisted in **Vultr → Account → API → Access Control**.
- **`connect.sh` times out waiting for IP match:**
  - Fresh servers take ~45–90s to finish installing WireGuard. Re-run `./scripts/mac/disconnect.sh && ./scripts/mac/connect.sh`.
  - Check that your network does not block outbound UDP `51820` (try `--port 443` on next setup).
  - Run `sudo wg show` to check whether a handshake completed.
- **`teardown.sh` says you are still connected:**
  Run `./scripts/mac/disconnect.sh`. If you imported `.vpn/vultr-vpn.conf` into the WireGuard macOS GUI app, deactivate it there as well.
- **Permission denied when running `./scripts/mac/*.sh`:**
  Run `chmod +x scripts/mac/*.sh`.
- **Lost local `terraform/terraform.tfstate`:**
  Manually delete the server, firewall group, and startup script at https://my.vultr.com/ to stop billing.
