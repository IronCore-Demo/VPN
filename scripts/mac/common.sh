#!/usr/bin/env bash
# Shared helpers for Vultr WireGuard VPN lifecycle scripts on macOS.
# Written to be compatible with macOS default Bash 3.2 as well as Bash 4+/5+.

# Ensure Homebrew binaries are available (Apple Silicon and Intel Macs)
for _hb_dir in /opt/homebrew/bin /usr/local/bin; do
  if [ -d "$_hb_dir" ]; then
    case ":$PATH:" in
      *":$_hb_dir:"*) ;;
      *) PATH="$_hb_dir:$PATH" ;;
    esac
  fi
done
export PATH

VPN_TUNNEL_NAME="vultr-vpn"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$SCRIPTS_DIR/.." && pwd)"
TERRAFORM_DIR="$REPO_ROOT/terraform"
VPN_DIR="$REPO_ROOT/.vpn"
CLIENT_CONFIG="$VPN_DIR/${VPN_TUNNEL_NAME}.conf"
STATE_FILE="$VPN_DIR/state.json"
TFVARS_FILE="$VPN_DIR/terraform.tfvars.json"
TFSTATE_FILE="$TERRAFORM_DIR/terraform.tfstate"
WG_RUN_NAME_FILE="/var/run/wireguard/${VPN_TUNNEL_NAME}.name"

# ANSI colors (disabled if not a TTY)
if [ -t 1 ]; then
  C_RED='\033[0;31m'
  C_GREEN='\033[0;32m'
  C_YELLOW='\033[0;33m'
  C_CYAN='\033[0;36m'
  C_GRAY='\033[0;90m'
  C_RESET='\033[0m'
else
  C_RED=''
  C_GREEN=''
  C_YELLOW=''
  C_CYAN=''
  C_GRAY=''
  C_RESET=''
fi

require_cmd() {
  local cmd="$1"
  local hint="$2"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '%bERROR:%b Required tool '\''%s'\'' was not found in PATH.\n' "$C_RED" "$C_RESET" "$cmd" >&2
    printf '%bInstall hint:%b %s\n' "$C_YELLOW" "$C_RESET" "$hint" >&2
    exit 1
  fi
}

require_vultr_api_key() {
  if [ -z "${VULTR_API_KEY:-}" ]; then
    printf '\n%bERROR:%b VULTR_API_KEY environment variable is not set.\n' "$C_RED" "$C_RESET" >&2
    printf '%bSet it with:%b  export VULTR_API_KEY="your-vultr-api-key"\n' "$C_YELLOW" "$C_RESET" >&2
    printf 'See README.mac.md for how to generate a key and whitelist your IP in Vultr.\n\n' >&2
    exit 1
  fi
}

vultr_api_get() {
  local path="$1"
  local tmp_body http_code
  tmp_body="$(mktemp)"
  http_code="$(curl -sS -m 20 -o "$tmp_body" -w "%{http_code}" \
    -H "Authorization: Bearer ${VULTR_API_KEY}" \
    -H "Accept: application/json" \
    "https://api.vultr.com/v2${path}")" || {
      rm -f "$tmp_body"
      printf '%bERROR:%b Network request to Vultr API failed for %s\n' "$C_RED" "$C_RESET" "$path" >&2
      exit 1
    }

  if [ "$http_code" = "401" ] || [ "$http_code" = "403" ]; then
    rm -f "$tmp_body"
    printf '%bERROR:%b Vultr API authentication failed (HTTP %s) for %s.\n' "$C_RED" "$C_RESET" "$http_code" "$path" >&2
    printf '%bHint:%b Check VULTR_API_KEY and ensure your current public IP is whitelisted in Vultr -> Account -> API -> Access Control.\n' "$C_YELLOW" "$C_RESET" >&2
    exit 1
  fi

  if [ "$http_code" -lt 200 ] || [ "$http_code" -ge 300 ]; then
    printf '%bERROR:%b Vultr API returned HTTP %s for %s:\n' "$C_RED" "$C_RESET" "$http_code" "$path" >&2
    cat "$tmp_body" >&2
    printf '\n' >&2
    rm -f "$tmp_body"
    exit 1
  fi

  cat "$tmp_body"
  rm -f "$tmp_body"
}

terraform_has_resources() {
  if [ ! -f "$TFSTATE_FILE" ]; then
    return 1
  fi
  if command -v jq >/dev/null 2>&1; then
    local count
    count="$(jq -r '(.resources // []) | length' "$TFSTATE_FILE" 2>/dev/null || echo "1")"
    if [ "$count" -gt 0 ] 2>/dev/null; then
      return 0
    fi
    return 1
  fi
  # Fallback if jq is missing: conservatively assume state contains resources if non-empty
  [ -s "$TFSTATE_FILE" ]
}

get_expected_server_ip() {
  local ip=""
  if [ -f "$STATE_FILE" ] && command -v jq >/dev/null 2>&1; then
    ip="$(jq -r '.server_ip // empty' "$STATE_FILE" 2>/dev/null || true)"
  fi
  if [ -z "$ip" ] && [ -f "$TFSTATE_FILE" ] && command -v terraform >/dev/null 2>&1; then
    ip="$(terraform -chdir="$TERRAFORM_DIR" output -raw server_ip 2>/dev/null || true)"
  fi
  printf '%s' "$ip"
}

# Prints normalized JSON: {"ip":...,"city":...,"region":...,"country":...,"org":...,"service":...}
# Returns non-zero if all geolocation services fail.
get_public_ip_info() {
  local timeout_sec="${1:-8}"
  local raw ip

  # 1. ipinfo.io
  raw="$(curl -sS -m "$timeout_sec" "https://ipinfo.io/json" 2>/dev/null || true)"
  if [ -n "$raw" ]; then
    ip="$(printf '%s' "$raw" | jq -r '.ip // empty' 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      printf '%s' "$raw" | jq -c '{
        ip: (.ip // "Unknown"),
        city: (.city // "Unknown"),
        region: (.region // "Unknown"),
        country: (.country // "Unknown"),
        org: (.org // "Unknown"),
        service: "ipinfo.io"
      }'
      return 0
    fi
  fi

  # 2. ipapi.co
  raw="$(curl -sS -m "$timeout_sec" "https://ipapi.co/json/" 2>/dev/null || true)"
  if [ -n "$raw" ]; then
    ip="$(printf '%s' "$raw" | jq -r '.ip // empty' 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      printf '%s' "$raw" | jq -c '{
        ip: (.ip // "Unknown"),
        city: (.city // "Unknown"),
        region: (.region // "Unknown"),
        country: (.country_name // "Unknown"),
        org: (.org // "Unknown"),
        service: "ipapi.co"
      }'
      return 0
    fi
  fi

  # 3. ipwho.is
  raw="$(curl -sS -m "$timeout_sec" "https://ipwho.is/" 2>/dev/null || true)"
  if [ -n "$raw" ]; then
    ip="$(printf '%s' "$raw" | jq -r '.ip // empty' 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      printf '%s' "$raw" | jq -c '{
        ip: (.ip // "Unknown"),
        city: (.city // "Unknown"),
        region: (.region // "Unknown"),
        country: (.country // "Unknown"),
        org: (.connection.isp // "Unknown"),
        service: "ipwho.is"
      }'
      return 0
    fi
  fi

  return 1
}

format_ip_info() {
  local info_json="${1:-}"
  if [ -z "$info_json" ]; then
    printf '(unable to determine public IP)'
    return 0
  fi
  printf '%s' "$info_json" | jq -r '"\(.ip)  |  \(.city), \(.region), \(.country)  |  \(.org)  (via \(.service))"'
}

# Checks if the VPN tunnel is currently active on macOS.
# Populates global array VPN_CONNECTED_REASONS and returns 0 if connected, 1 if disconnected.
check_vpn_connected() {
  local expected_ip="${1:-}"
  VPN_CONNECTED_REASONS=()

  # Check 1: wg-quick macOS runtime name file + utun interface
  if [ -e "$WG_RUN_NAME_FILE" ]; then
    local utun_name=""
    utun_name="$(cat "$WG_RUN_NAME_FILE" 2>/dev/null || true)"
    if [ -n "$utun_name" ] && ifconfig "$utun_name" >/dev/null 2>&1; then
      VPN_CONNECTED_REASONS+=("WireGuard tunnel '$VPN_TUNNEL_NAME' is active on interface '$utun_name'")
    else
      VPN_CONNECTED_REASONS+=("WireGuard runtime file '$WG_RUN_NAME_FILE' exists")
    fi
  fi

  # Check 2: macOS WireGuard GUI app (in case user imported vultr-vpn.conf into the App Store client)
  if command -v scutil >/dev/null 2>&1; then
    if scutil --nc list 2>/dev/null | grep -E "^\* \(Connected\)" | grep -qi "$VPN_TUNNEL_NAME"; then
      VPN_CONNECTED_REASONS+=("macOS VPN service matching '$VPN_TUNNEL_NAME' reports Connected")
    fi
  fi

  # Check 3: Live public IP matches provisioned Vultr server IP
  if [ -n "$expected_ip" ] && command -v jq >/dev/null 2>&1; then
    local info_json current_ip
    info_json="$(get_public_ip_info 6 || true)"
    if [ -n "$info_json" ]; then
      current_ip="$(printf '%s' "$info_json" | jq -r '.ip // empty')"
      if [ -n "$current_ip" ] && [ "$current_ip" = "$expected_ip" ]; then
        VPN_CONNECTED_REASONS+=("Public IP ($current_ip) currently matches the VPN server IP ($expected_ip)")
      fi
    fi
  fi

  if [ "${#VPN_CONNECTED_REASONS[@]}" -gt 0 ]; then
    return 0
  fi
  return 1
}
