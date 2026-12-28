#!/usr/bin/env bash
# Connects to the provisioned Vultr WireGuard VPN on macOS and verifies your IP & location.
# Invokes sudo internally only for wg-quick so repo/state files remain owned by your user.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

WAIT_SECONDS=180

usage() {
  cat <<'EOF'
Usage: ./scripts/mac/connect.sh [--wait-seconds <num>]

Options:
  --wait-seconds <num>  Max seconds to wait for tunnel handshake & IP verification (default: 180).
  -h, --help            Show this help message.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --wait-seconds) WAIT_SECONDS="${2:-}"; shift 2 ;;
    -h|--help)      usage; exit 0 ;;
    *)
      printf '%bERROR:%b Unknown option: %s\n' "$C_RED" "$C_RESET" "$1" >&2
      usage
      exit 1
      ;;
  esac
done

require_cmd wg-quick "brew install wireguard-tools bash"
require_cmd jq       "brew install jq"
require_cmd curl     "Install curl (built into macOS)"

if [ ! -f "$CLIENT_CONFIG" ]; then
  printf '%bERROR:%b Client config not found at %s\n' "$C_RED" "$C_RESET" "$CLIENT_CONFIG" >&2
  printf '%bHint:%b Run ./scripts/mac/setup.sh first to provision the Vultr VPN server.\n' "$C_YELLOW" "$C_RESET" >&2
  exit 1
fi

EXPECTED_IP="$(get_expected_server_ip)"
if [ -z "$EXPECTED_IP" ]; then
  printf '%bERROR:%b Could not determine expected VPN server IP from .vpn/state.json or Terraform state.\n' "$C_RED" "$C_RESET" >&2
  exit 1
fi

CITY=""
COUNTRY=""
REGION=""
VPN_PORT="51820"
if [ -f "$STATE_FILE" ]; then
  CITY="$(jq -r '.city // empty' "$STATE_FILE")"
  COUNTRY="$(jq -r '.country // empty' "$STATE_FILE")"
  REGION="$(jq -r '.region // empty' "$STATE_FILE")"
  VPN_PORT="$(jq -r '.vpn_port // 51820' "$STATE_FILE")"
fi

# Check if already connected
if [ -e "$WG_RUN_NAME_FILE" ]; then
  printf '%bVPN tunnel '\''%s'\'' is already active.%b\n' "$C_YELLOW" "$VPN_TUNNEL_NAME" "$C_RESET"
  printf '%bVerifying current public IP and location...%b\n' "$C_CYAN" "$C_RESET"
  CURRENT_INFO="$(get_public_ip_info 10 || true)"
  printf 'Current: %s\n' "$(format_ip_info "$CURRENT_INFO")"
  CURRENT_IP=""
  if [ -n "$CURRENT_INFO" ]; then
    CURRENT_IP="$(printf '%s' "$CURRENT_INFO" | jq -r '.ip // empty')"
  fi
  if [ "$CURRENT_IP" = "$EXPECTED_IP" ]; then
    printf '%bVERIFIED:%b Traffic is routed through your Vultr server (%s).\n' "$C_GREEN" "$C_RESET" "$EXPECTED_IP"
    exit 0
  else
    printf '%bWARNING:%b Tunnel is up, but public IP does not match expected server IP (%s).\n' "$C_RED" "$C_RESET" "$EXPECTED_IP" >&2
    exit 1
  fi
fi

# Capture pre-VPN IP and location
printf '\n%bChecking public IP BEFORE connecting...%b\n' "$C_CYAN" "$C_RESET"
BEFORE_INFO="$(get_public_ip_info 10 || true)"
printf 'Before VPN : %s\n' "$(format_ip_info "$BEFORE_INFO")"
if [ -n "$CITY" ]; then
  printf 'Target VPN : %s  |  %s, %s (%s)\n' "$EXPECTED_IP" "$CITY" "$COUNTRY" "$REGION"
else
  printf 'Target VPN : %s\n' "$EXPECTED_IP"
fi

# Start WireGuard tunnel (preserve PATH so Homebrew bash/wg are found under sudo)
WG_QUICK_BIN="$(command -v wg-quick)"
printf '\n%bStarting WireGuard tunnel '\''%s'\'' (may prompt for your macOS password)...%b\n' "$C_CYAN" "$VPN_TUNNEL_NAME" "$C_RESET"
sudo env "PATH=$PATH" "$WG_QUICK_BIN" up "$CLIENT_CONFIG"

# Poll geolocation until public IP matches the Vultr server IP
printf '%bVerifying IP and location (waiting up to %ss for server bootstrap & handshake)...%b\n' \
  "$C_CYAN" "$WAIT_SECONDS" "$C_RESET"

START_EPOCH="$(date +%s)"
DEADLINE_EPOCH="$((START_EPOCH + WAIT_SECONDS))"
AFTER_INFO=""
VERIFIED=0
ATTEMPT=0

while [ "$(date +%s)" -lt "$DEADLINE_EPOCH" ]; do
  ATTEMPT="$((ATTEMPT + 1))"
  sleep 5
  AFTER_INFO="$(get_public_ip_info 6 || true)"
  AFTER_IP=""
  if [ -n "$AFTER_INFO" ]; then
    AFTER_IP="$(printf '%s' "$AFTER_INFO" | jq -r '.ip // empty')"
  fi
  if [ "$AFTER_IP" = "$EXPECTED_IP" ]; then
    VERIFIED=1
    break
  fi
  NOW_EPOCH="$(date +%s)"
  REMAINING="$((DEADLINE_EPOCH - NOW_EPOCH))"
  [ "$REMAINING" -lt 0 ] && REMAINING=0
  if [ -n "$AFTER_IP" ]; then
    printf '%b  [attempt %d, %ss left] Current IP: %s (waiting for %s)...%b\n' \
      "$C_GRAY" "$ATTEMPT" "$REMAINING" "$AFTER_IP" "$EXPECTED_IP" "$C_RESET"
  else
    printf '%b  [attempt %d, %ss left] Waiting for tunnel handshake / internet over VPN...%b\n' \
      "$C_GRAY" "$ATTEMPT" "$REMAINING" "$C_RESET"
  fi
done

printf '\n'
if [ "$VERIFIED" -eq 1 ]; then
  printf '%b============================================================%b\n' "$C_GREEN" "$C_RESET"
  printf '%b VPN CONNECTED & LOCATION VERIFIED!%b\n' "$C_GREEN" "$C_RESET"
  printf '%b============================================================%b\n' "$C_GREEN" "$C_RESET"
  printf ' Before VPN : %s\n' "$(format_ip_info "$BEFORE_INFO")"
  printf ' After  VPN : %s\n' "$(format_ip_info "$AFTER_INFO")"
  printf ' Expected   : %s\n\n' "$EXPECTED_IP"
  printf '%b To disconnect       :%b ./scripts/mac/disconnect.sh\n' "$C_CYAN" "$C_RESET"
  printf '%b To stop all billing :%b ./scripts/mac/disconnect.sh  then  ./scripts/mac/teardown.sh\n\n' "$C_CYAN" "$C_RESET"
  exit 0
fi

printf '%b============================================================%b\n' "$C_RED" "$C_RESET"
printf '%b WARNING: Could not verify VPN exit IP within %ss%b\n' "$C_RED" "$WAIT_SECONDS" "$C_RESET"
printf '%b============================================================%b\n' "$C_RED" "$C_RESET"
printf ' Expected IP : %s\n' "$EXPECTED_IP"
printf ' Actual IP   : %s\n\n' "$(format_ip_info "$AFTER_INFO")"
printf '%bTroubleshooting:%b\n' "$C_YELLOW" "$C_RESET"
printf '  - If the server was just created, bootstrap may still be running.\n'
printf '    Re-run: ./scripts/mac/disconnect.sh && ./scripts/mac/connect.sh\n'
printf '  - Check your network/ISP does not block outbound UDP port %s.\n' "$VPN_PORT"
printf '  - Check tunnel status with: sudo wg show\n\n'
exit 1
