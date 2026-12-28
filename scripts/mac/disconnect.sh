#!/usr/bin/env bash
# Disconnects from the Vultr WireGuard VPN tunnel on macOS.
# NOTE: Disconnecting does NOT destroy the Vultr server or stop billing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

SKIP_VERIFY=0

usage() {
  cat <<'EOF'
Usage: ./scripts/mac/disconnect.sh [--skip-verify]

Options:
  --skip-verify  Skip checking your public IP after disconnecting.
  -h, --help     Show this help message.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --skip-verify) SKIP_VERIFY=1; shift ;;
    -h|--help)     usage; exit 0 ;;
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

EXPECTED_IP="$(get_expected_server_ip)"
WG_QUICK_BIN="$(command -v wg-quick)"

if [ ! -e "$WG_RUN_NAME_FILE" ]; then
  printf '\n%bVPN tunnel '\''%s'\'' is not active (already disconnected).%b\n' "$C_YELLOW" "$VPN_TUNNEL_NAME" "$C_RESET"
else
  printf '\n%bDisconnecting WireGuard tunnel '\''%s'\'' (may prompt for your macOS password)...%b\n' \
    "$C_CYAN" "$VPN_TUNNEL_NAME" "$C_RESET"
  if [ -f "$CLIENT_CONFIG" ]; then
    sudo env "PATH=$PATH" "$WG_QUICK_BIN" down "$CLIENT_CONFIG"
  else
    # Fallback if config file was removed while tunnel was still up
    sudo env "PATH=$PATH" "$WG_QUICK_BIN" down "$VPN_TUNNEL_NAME"
  fi
  printf '%bDisconnected successfully.%b\n' "$C_GREEN" "$C_RESET"
fi

if [ "$SKIP_VERIFY" -eq 0 ]; then
  sleep 2
  printf '%bChecking public IP after disconnect...%b\n' "$C_CYAN" "$C_RESET"
  INFO="$(get_public_ip_info 10 || true)"
  printf 'Current IP : %s\n' "$(format_ip_info "$INFO")"
  CURRENT_IP=""
  if [ -n "$INFO" ]; then
    CURRENT_IP="$(printf '%s' "$INFO" | jq -r '.ip // empty')"
  fi
  if [ -n "$EXPECTED_IP" ] && [ "$CURRENT_IP" = "$EXPECTED_IP" ]; then
    printf '\n%bWARNING:%b Your public IP STILL matches the Vultr VPN server (%s)!\n' "$C_RED" "$C_RESET" "$EXPECTED_IP" >&2
    printf '%bCheck the WireGuard macOS app in case you imported the tunnel manually.%b\n' "$C_YELLOW" "$C_RESET" >&2
    exit 1
  fi
fi

if terraform_has_resources; then
  printf '\n%bREMINDER:%b Your Vultr VPN server is STILL RUNNING and billing hourly.\n' "$C_YELLOW" "$C_RESET"
  printf '          To delete the server and stop billing, run:  ./scripts/mac/teardown.sh\n\n'
fi
