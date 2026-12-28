#!/usr/bin/env bash
# Destroys the Vultr VPN server, firewall, startup script, and local VPN config to stop billing (macOS).
# Safety guard: Refuses to run if you are still connected to the VPN!

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0

usage() {
  cat <<'EOF'
Usage: ./scripts/mac/teardown.sh [--force]

Options:
  --force     Skip the confirmation prompt (does NOT bypass the active VPN safety guard).
  -h, --help  Show this help message.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --force)   FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      printf '%bERROR:%b Unknown option: %s\n' "$C_RED" "$C_RESET" "$1" >&2
      usage
      exit 1
      ;;
  esac
done

require_cmd terraform "brew tap hashicorp/tap && brew install hashicorp/tap/terraform"
require_cmd jq        "brew install jq"
require_cmd curl      "Install curl (built into macOS)"

EXPECTED_IP="$(get_expected_server_ip)"

# --- CRITICAL SAFETY GUARD: block teardown while connected to the VPN ---
printf '\n%bChecking that you are disconnected from the VPN...%b\n' "$C_CYAN" "$C_RESET"
if check_vpn_connected "$EXPECTED_IP"; then
  printf '\n%b============================================================%b\n' "$C_RED" "$C_RESET"
  printf '%b TEARDOWN BLOCKED: YOU ARE STILL CONNECTED TO THE VPN!%b\n' "$C_RED" "$C_RESET"
  printf '%b============================================================%b\n' "$C_RED" "$C_RESET"
  for reason in "${VPN_CONNECTED_REASONS[@]}"; do
    printf '%b  - %s%b\n' "$C_YELLOW" "$reason" "$C_RESET"
  done
  printf '\n Destroying the server while connected would cut off your connection\n'
  printf ' and could leave Terraform state inconsistent.\n\n'
  printf '%b Disconnect first:%b\n   ./scripts/mac/disconnect.sh\n' "$C_CYAN" "$C_RESET"
  printf '%b Then re-run:%b\n   ./scripts/mac/teardown.sh\n\n' "$C_CYAN" "$C_RESET"
  exit 1
fi

if ! terraform_has_resources; then
  printf '%bNo active Vultr resources found in Terraform state.%b\n' "$C_YELLOW" "$C_RESET"
  if [ -d "$VPN_DIR" ]; then
    printf '%bCleaning up leftover local files in %s...%b\n' "$C_CYAN" "$VPN_DIR" "$C_RESET"
    rm -rf "$VPN_DIR"
  fi
  printf '%bEverything is already torn down. No server billing from this project.%b\n' "$C_GREEN" "$C_RESET"
  exit 0
fi

require_vultr_api_key

printf '\n%bReady to destroy the following Vultr VPN deployment:%b\n' "$C_YELLOW" "$C_RESET"
if [ -f "$STATE_FILE" ]; then
  printf '  Instance ID : %s\n' "$(jq -r '.instance_id // "Unknown"' "$STATE_FILE")"
  printf '  Server IP   : %s\n' "$(jq -r '.server_ip // "Unknown"' "$STATE_FILE")"
  printf '  Region      : %s, %s (%s)\n' \
    "$(jq -r '.city // "Unknown"' "$STATE_FILE")" \
    "$(jq -r '.country // "Unknown"' "$STATE_FILE")" \
    "$(jq -r '.region // "Unknown"' "$STATE_FILE")"
  printf '  Plan        : %s\n' "$(jq -r '.plan // "Unknown"' "$STATE_FILE")"
elif [ -n "$EXPECTED_IP" ]; then
  printf '  Server IP   : %s\n' "$EXPECTED_IP"
fi
printf '  Resources   : Vultr instance, firewall group & rules, startup script\n'
printf '  Local files : %s (keys, client config, state metadata)\n\n' "$VPN_DIR"

if [ "$FORCE" -eq 0 ]; then
  printf 'Destroy everything now to stop Vultr billing? (yes/no): '
  IFS= read -r confirm || exit 0
  confirm="$(printf '%s' "$confirm" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  if [ "$confirm" != "y" ] && [ "$confirm" != "yes" ]; then
    printf '%bTeardown cancelled. The Vultr server is STILL RUNNING and billing.%b\n' "$C_YELLOW" "$C_RESET"
    exit 0
  fi
fi

# --- Run terraform destroy ---
printf '\n%bRunning terraform destroy...%b\n' "$C_CYAN" "$C_RESET"
if [ -f "$TFVARS_FILE" ]; then
  terraform -chdir="$TERRAFORM_DIR" destroy -auto-approve -input=false -var-file="$TFVARS_FILE"
else
  # Fallback in case .vpn/terraform.tfvars.json was manually removed
  FALLBACK_REGION="ewr"
  if [ -f "$STATE_FILE" ]; then
    FALLBACK_REGION="$(jq -r '.region // "ewr"' "$STATE_FILE")"
  fi
  terraform -chdir="$TERRAFORM_DIR" destroy -auto-approve -input=false \
    -var="region=${FALLBACK_REGION}" \
    -var="server_private_key=unused-during-destroy" \
    -var="client_public_key=unused-during-destroy"
fi

# --- Clean up local ephemeral VPN keys & configs ---
if [ -d "$VPN_DIR" ]; then
  printf '%bRemoving local VPN keys and config (%s)...%b\n' "$C_CYAN" "$VPN_DIR" "$C_RESET"
  rm -rf "$VPN_DIR"
fi

printf '\n%b============================================================%b\n' "$C_GREEN" "$C_RESET"
printf '%b TEARDOWN COMPLETE — BILLING STOPPED%b\n' "$C_GREEN" "$C_RESET"
printf '%b============================================================%b\n' "$C_GREEN" "$C_RESET"
printf ' All Vultr resources (server, firewall, startup script) and\n'
printf ' local ephemeral WireGuard keys have been deleted.\n\n'
printf '%b Run ./scripts/mac/setup.sh whenever you need a VPN again.%b\n\n' "$C_CYAN" "$C_RESET"
