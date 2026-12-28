#!/usr/bin/env bash
# Provisions a temporary WireGuard VPN server on Vultr using Terraform (macOS).
# Compatible with macOS default Bash 3.2+.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

REGION=""
PLAN=""
VPN_PORT="51820"
LABEL="personal-vpn"
LIST_REGIONS=0
AUTO_CONNECT=0

usage() {
  cat <<'EOF'
Usage: ./scripts/mac/setup.sh [options]

Options:
  --region <id>       Vultr region ID (e.g., ewr, lax, fra, sgp). Omit for interactive menu.
  --plan <id>         Vultr plan ID (e.g., vc2-1c-1gb). Omit for cheapest available vc2 plan.
  --port <num>        UDP port for WireGuard (default: 51820).
  --label <name>      Label/hostname prefix for the server (default: personal-vpn).
  --list-regions      List available Vultr regions and exit without creating anything.
  --auto-connect      Automatically run connect.sh after provisioning finishes.
  -h, --help          Show this help message.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --region)       REGION="${2:-}"; shift 2 ;;
    --plan)         PLAN="${2:-}"; shift 2 ;;
    --port)         VPN_PORT="${2:-}"; shift 2 ;;
    --label)        LABEL="${2:-}"; shift 2 ;;
    --list-regions) LIST_REGIONS=1; shift ;;
    --auto-connect) AUTO_CONNECT=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)
      printf '%bERROR:%b Unknown option: %s\n' "$C_RED" "$C_RESET" "$1" >&2
      usage
      exit 1
      ;;
  esac
done

# --- Preflight checks ---
require_cmd terraform "brew tap hashicorp/tap && brew install hashicorp/tap/terraform"
require_cmd wg        "brew install wireguard-tools bash"
require_cmd jq        "brew install jq"
require_cmd curl      "Install curl (built into macOS)"
require_vultr_api_key

if [ "$LIST_REGIONS" -eq 0 ] && terraform_has_resources; then
  existing_ip="$(get_expected_server_ip)"
  printf '\n%bERROR:%b A Vultr VPN server is already provisioned in Terraform state.\n' "$C_RED" "$C_RESET" >&2
  if [ -n "$existing_ip" ]; then
    printf '%bExisting server IP:%b %s\n' "$C_YELLOW" "$C_RESET" "$existing_ip" >&2
  fi
  printf '%bHint:%b Run ./scripts/mac/teardown.sh first (after disconnecting) to avoid duplicate billing.\n\n' "$C_YELLOW" "$C_RESET" >&2
  exit 1
fi

# --- Fetch live regions and plans ---
printf '\n%bFetching available Vultr regions and plans...%b\n' "$C_CYAN" "$C_RESET"
REGIONS_JSON="$(vultr_api_get "/regions?per_page=100")"
PLANS_JSON="$(vultr_api_get "/plans?per_page=500")"

# Build TSV lines: id \t city \t country \t continent \t plan_id \t monthly_cost \t hourly_est
ROWS_TSV="$(
  jq -nr \
    --argjson regions "$REGIONS_JSON" \
    --argjson plans "$PLANS_JSON" \
    --arg filter_plan "$PLAN" '
    ($regions.regions | sort_by(.continent, .country, .city))[] as $r |
    (
      if $filter_plan != "" then
        [$plans.plans[] | select(.id == $filter_plan and ((.locations // []) | index($r.id)))]
      else
        [$plans.plans[] | select(.type == "vc2" and ((.locations // []) | index($r.id)))]
        | sort_by(.monthly_cost, .ram)
      end
    ) as $avail |
    select(($avail | length) > 0) |
    ($avail[0]) as $p |
    (($p.monthly_cost / 672 * 10000 | round) / 10000) as $hourly |
    [$r.id, $r.city, $r.country, $r.continent, $p.id, ($p.monthly_cost | tostring), ($hourly | tostring)] | @tsv
  '
)"

if [ -z "$ROWS_TSV" ]; then
  if [ -n "$PLAN" ]; then
    printf '%bERROR:%b No Vultr regions currently have plan '\''%s'\'' available.\n' "$C_RED" "$C_RESET" "$PLAN" >&2
  else
    printf '%bERROR:%b No Vultr regions with available vc2 plans were returned.\n' "$C_RED" "$C_RESET" >&2
  fi
  exit 1
fi

ROW_IDS=()
ROW_CITIES=()
ROW_COUNTRIES=()
ROW_CONTINENTS=()
ROW_PLANS=()
ROW_MONTHLY=()
ROW_HOURLY=()

while IFS=$'\t' read -r r_id r_city r_country r_continent r_plan r_monthly r_hourly; do
  [ -z "$r_id" ] && continue
  ROW_IDS+=("$r_id")
  ROW_CITIES+=("$r_city")
  ROW_COUNTRIES+=("$r_country")
  ROW_CONTINENTS+=("$r_continent")
  ROW_PLANS+=("$r_plan")
  ROW_MONTHLY+=("$r_monthly")
  ROW_HOURLY+=("$r_hourly")
done <<EOF
$ROWS_TSV
EOF

ROW_COUNT="${#ROW_IDS[@]}"

show_regions_table() {
  printf '\n%b%4s  %-6s  %-20s  %-8s  %-16s  %-14s  %s%b\n' \
    "$C_GREEN" "#" "ID" "City" "Country" "Continent" "Default Plan" "Est. Cost" "$C_RESET"
  printf '%4s  %-6s  %-20s  %-8s  %-16s  %-14s  %s\n' \
    "---" "----" "--------------------" "-------" "---------------" "-------------" "------------------------"
  local i cost_str
  for ((i = 0; i < ROW_COUNT; i++)); do
    cost_str="$(printf '$%.2f/mo (~$%.4f/hr)' "${ROW_MONTHLY[$i]}" "${ROW_HOURLY[$i]}")"
    printf '%4d  %-6s  %-20s  %-8s  %-16s  %-14s  %s\n' \
      "$((i + 1))" "${ROW_IDS[$i]}" "${ROW_CITIES[$i]}" "${ROW_COUNTRIES[$i]}" "${ROW_CONTINENTS[$i]}" "${ROW_PLANS[$i]}" "$cost_str"
  done
  printf '\n'
}

if [ "$LIST_REGIONS" -eq 1 ]; then
  show_regions_table
  exit 0
fi

# --- Select region ---
SEL_IDX=-1
if [ -n "$REGION" ]; then
  target="$(printf '%s' "$REGION" | tr '[:upper:]' '[:lower:]')"
  for ((i = 0; i < ROW_COUNT; i++)); do
    if [ "${ROW_IDS[$i]}" = "$target" ]; then
      SEL_IDX="$i"
      break
    fi
  done
  if [ "$SEL_IDX" -lt 0 ]; then
    printf '%bERROR:%b Region '\''%s'\'' is not available with the requested plan.\n' "$C_RED" "$C_RESET" "$REGION" >&2
    show_regions_table
    exit 1
  fi
else
  show_regions_table
  while [ "$SEL_IDX" -lt 0 ]; do
    printf 'Select a region by number (1-%d) or ID (e.g. ewr), or '\''q'\'' to quit: ' "$ROW_COUNT"
    IFS= read -r choice || exit 0
    choice="$(printf '%s' "$choice" | tr -d '[:space:]')"
    [ -z "$choice" ] && continue
    if [ "$choice" = "q" ] || [ "$choice" = "Q" ]; then
      printf '%bSetup cancelled.%b\n' "$C_YELLOW" "$C_RESET"
      exit 0
    fi
    if printf '%s' "$choice" | grep -Eq '^[0-9]+$' && [ "$choice" -ge 1 ] && [ "$choice" -le "$ROW_COUNT" ]; then
      SEL_IDX="$((choice - 1))"
    else
      target="$(printf '%s' "$choice" | tr '[:upper:]' '[:lower:]')"
      for ((i = 0; i < ROW_COUNT; i++)); do
        if [ "${ROW_IDS[$i]}" = "$target" ]; then
          SEL_IDX="$i"
          break
        fi
      done
      if [ "$SEL_IDX" -lt 0 ]; then
        printf '%bInvalid selection '\''%s'\''. Enter a number 1-%d or a region ID from the table.%b\n' \
          "$C_YELLOW" "$choice" "$ROW_COUNT" "$C_RESET"
      fi
    fi
  done
fi

SEL_REGION="${ROW_IDS[$SEL_IDX]}"
SEL_CITY="${ROW_CITIES[$SEL_IDX]}"
SEL_COUNTRY="${ROW_COUNTRIES[$SEL_IDX]}"
SEL_PLAN="${ROW_PLANS[$SEL_IDX]}"
SEL_MONTHLY="${ROW_MONTHLY[$SEL_IDX]}"
SEL_HOURLY="${ROW_HOURLY[$SEL_IDX]}"

# Re-verify live availability for the chosen region + plan
printf '\n%bVerifying live availability in %s, %s (%s) for plan %s...%b\n' \
  "$C_CYAN" "$SEL_CITY" "$SEL_COUNTRY" "$SEL_REGION" "$SEL_PLAN" "$C_RESET"
AVAIL_JSON="$(vultr_api_get "/regions/${SEL_REGION}/availability")"
if ! printf '%s' "$AVAIL_JSON" | jq -e --arg p "$SEL_PLAN" '.available_plans | index($p) != null' >/dev/null; then
  printf '%bERROR:%b Plan '\''%s'\'' is no longer available in region '\''%s'\''. Re-run setup.sh to choose another.\n' \
    "$C_RED" "$C_RESET" "$SEL_PLAN" "$SEL_REGION" >&2
  exit 1
fi

printf '\nSelected region : %s, %s [%s]\n' "$SEL_CITY" "$SEL_COUNTRY" "$SEL_REGION"
printf 'Selected plan   : %s (~$%.4f/hr, max $%.2f/mo)\n' "$SEL_PLAN" "$SEL_HOURLY" "$SEL_MONTHLY"
printf 'WireGuard port  : UDP %s\n\n' "$VPN_PORT"

# --- Generate fresh ephemeral WireGuard keypairs ---
printf '%bGenerating fresh ephemeral WireGuard keypairs...%b\n' "$C_CYAN" "$C_RESET"
SERVER_PRIVATE_KEY="$(wg genkey)"
SERVER_PUBLIC_KEY="$(printf '%s' "$SERVER_PRIVATE_KEY" | wg pubkey)"
CLIENT_PRIVATE_KEY="$(wg genkey)"
CLIENT_PUBLIC_KEY="$(printf '%s' "$CLIENT_PRIVATE_KEY" | wg pubkey)"

mkdir -p "$VPN_DIR"
chmod 700 "$VPN_DIR"

umask 077
jq -n \
  --arg region "$SEL_REGION" \
  --arg plan "$SEL_PLAN" \
  --arg label "$LABEL" \
  --argjson vpn_port "$VPN_PORT" \
  --arg server_private_key "$SERVER_PRIVATE_KEY" \
  --arg client_public_key "$CLIENT_PUBLIC_KEY" \
  '{
    region: $region,
    plan: $plan,
    label: $label,
    vpn_port: $vpn_port,
    server_private_key: $server_private_key,
    client_public_key: $client_public_key
  }' > "$TFVARS_FILE"
chmod 600 "$TFVARS_FILE"

# --- Provision via Terraform ---
printf '%bInitializing Terraform...%b\n' "$C_CYAN" "$C_RESET"
terraform -chdir="$TERRAFORM_DIR" init -input=false

printf '\n%bProvisioning Vultr server in %s (%s)...%b\n' "$C_CYAN" "$SEL_CITY" "$SEL_REGION" "$C_RESET"
terraform -chdir="$TERRAFORM_DIR" apply -auto-approve -input=false -var-file="$TFVARS_FILE"

SERVER_IP="$(terraform -chdir="$TERRAFORM_DIR" output -raw server_ip)"
SERVER_IPV6="$(terraform -chdir="$TERRAFORM_DIR" output -raw server_ipv6)"
INSTANCE_ID="$(terraform -chdir="$TERRAFORM_DIR" output -raw instance_id)"

if [ -z "$SERVER_IP" ]; then
  printf '%bERROR:%b Terraform did not return a valid server_ip output.\n' "$C_RED" "$C_RESET" >&2
  exit 1
fi

# --- Write WireGuard client config ---
umask 077
cat > "$CLIENT_CONFIG" <<EOF
[Interface]
PrivateKey = ${CLIENT_PRIVATE_KEY}
Address = 10.66.66.2/32, fd42:42:42::2/128
DNS = 1.1.1.1, 1.0.0.1

[Peer]
PublicKey = ${SERVER_PUBLIC_KEY}
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = ${SERVER_IP}:${VPN_PORT}
PersistentKeepalive = 25
EOF
chmod 600 "$CLIENT_CONFIG"

CREATED_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
jq -n \
  --arg instance_id "$INSTANCE_ID" \
  --arg server_ip "$SERVER_IP" \
  --arg server_ipv6 "$SERVER_IPV6" \
  --arg region "$SEL_REGION" \
  --arg city "$SEL_CITY" \
  --arg country "$SEL_COUNTRY" \
  --arg plan "$SEL_PLAN" \
  --argjson monthly_cost "$SEL_MONTHLY" \
  --argjson hourly_est "$SEL_HOURLY" \
  --argjson vpn_port "$VPN_PORT" \
  --arg created_utc "$CREATED_UTC" \
  '{
    instance_id: $instance_id,
    server_ip: $server_ip,
    server_ipv6: $server_ipv6,
    region: $region,
    city: $city,
    country: $country,
    plan: $plan,
    monthly_cost: $monthly_cost,
    hourly_est: $hourly_est,
    vpn_port: $vpn_port,
    created_utc: $created_utc
  }' > "$STATE_FILE"
chmod 600 "$STATE_FILE"

printf '\n%b============================================================%b\n' "$C_GREEN" "$C_RESET"
printf '%b VPN server provisioned successfully!%b\n' "$C_GREEN" "$C_RESET"
printf '%b============================================================%b\n' "$C_GREEN" "$C_RESET"
printf ' Instance ID   : %s\n' "$INSTANCE_ID"
printf ' Server IP     : %s\n' "$SERVER_IP"
printf ' Region        : %s, %s (%s)\n' "$SEL_CITY" "$SEL_COUNTRY" "$SEL_REGION"
printf ' Plan          : %s (~$%.4f/hr)\n' "$SEL_PLAN" "$SEL_HOURLY"
printf ' Client Config : %s\n\n' "$CLIENT_CONFIG"
printf '%b NOTE:%b The server is now BILLING hourly on Vultr.\n' "$C_YELLOW" "$C_RESET"
printf '       First-boot WireGuard setup takes ~45-90 seconds.\n\n'
printf '%b Next steps:%b\n' "$C_CYAN" "$C_RESET"
printf '   1. Connect & verify       : ./scripts/mac/connect.sh\n'
printf '   2. Disconnect             : ./scripts/mac/disconnect.sh\n'
printf '   3. Destroy & stop billing : ./scripts/mac/teardown.sh\n\n'

if [ "$AUTO_CONNECT" -eq 1 ]; then
  "$SCRIPT_DIR/connect.sh"
fi
