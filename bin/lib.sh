#!/usr/bin/env bash
# Shared helpers for sample bin/* scripts. Source from sample root scripts only.
SAMPLE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORCE_APP="${SAMPLE_ROOT}/force-app"
FUNCTIONS_DIR="${SAMPLE_ROOT}/functions"
SCRIPTS_DIR="${SAMPLE_ROOT}/scripts"
ENV_FILE="${SAMPLE_ROOT}/.env"
ORG="${SF_TARGET_ORG:-sf-do-sample}"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"
}

load_env_var() {
  local key="$1"
  [[ -f "${ENV_FILE}" ]] || return 0
  local line
  line="$(grep -E "^${key}=" "${ENV_FILE}" | tail -1 || true)"
  [[ -n "${line}" ]] || return 0
  printf '%s' "${line#*=}"
}

# Export .env into the current shell (for doctl deploy templating).
# Parses KEY=VALUE lines (does not `source`, so unquoted PEMs with spaces are safe).
export_dotenv() {
  [[ -f "${ENV_FILE}" ]] || die "missing ${ENV_FILE} — copy env.example and fill values"
  local key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    # strip matching surrounding quotes
    if [[ "$value" =~ ^\"(.*)\"$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi
    export "${key}=${value}"
  done < "${ENV_FILE}"
}

sf_org() {
  sf "$@" --target-org "${ORG}"
}

resolve_do_token() {
  if [[ -n "${DIGITALOCEAN_TOKEN:-}" ]]; then
    printf '%s' "$DIGITALOCEAN_TOKEN"
    return
  fi
  if [[ -n "${DIGITALOCEAN_ACCESS_TOKEN:-}" ]]; then
    printf '%s' "$DIGITALOCEAN_ACCESS_TOKEN"
    return
  fi
  local from_env
  from_env="$(load_env_var DIGITALOCEAN_TOKEN)"
  if [[ -n "${from_env}" ]]; then
    printf '%s' "$from_env"
    return
  fi
  local cfg="${DOCTL_CONFIG:-$HOME/Library/Application Support/doctl/config.yaml}"
  [[ -f "$cfg" ]] || die "no DIGITALOCEAN_TOKEN and doctl config missing at $cfg"
  ruby -ryaml -e '
    cfg = YAML.load_file(ARGV[0])
    ctx = cfg["context"] || "default"
    token = (cfg["auth-contexts"] || {})[ctx]
    abort "no token for doctl context #{ctx}" if token.nil? || token.to_s.empty?
    print token
  ' "$cfg"
}

# Upsert an External Credential principal custom Token via Connect API.
upsert_ec_token() {
  local ec_name="$1"
  local principal="$2"
  local token="$3"

  need jq
  need curl
  need sf

  local sf_json sf_access_token sf_instance_url body_file resp_file http_code api_root
  sf_json="$(SF_TEMP_SHOW_SECRETS=true sf org display --target-org "${ORG}" --json)"
  sf_access_token="$(jq -r '.result.accessToken // empty' <<<"$sf_json")"
  sf_instance_url="$(jq -r '.result.instanceUrl // empty' <<<"$sf_json")"
  [[ -n "${sf_access_token}" && -n "${sf_instance_url}" ]] || die "could not resolve Salesforce access token"

  body_file="$(mktemp)"
  resp_file="$(mktemp)"
  trap 'rm -f "'"${body_file}"'" "'"${resp_file}"'"' RETURN

  jq -n --arg ec "$ec_name" --arg principal "$principal" --arg token "$token" '{
    externalCredential: $ec,
    principalName: $principal,
    principalType: "NamedPrincipal",
    authenticationProtocol: "Custom",
    credentials: {
      Token: { value: $token, encrypted: true }
    }
  }' >"${body_file}"

  api_root="${sf_instance_url}/services/data/v67.0/named-credentials/credential"
  log "External Credential ${ec_name}/${principal} Token ← Connect API"
  http_code="$(
    curl -sS -o "${resp_file}" -w '%{http_code}' \
      -X POST "${api_root}" \
      -H "Authorization: Bearer ${sf_access_token}" \
      -H "Content-Type: application/json" \
      --data @"${body_file}"
  )"
  if [[ "${http_code}" == "200" || "${http_code}" == "201" ]]; then
    log "Credential created (HTTP ${http_code})"
    return 0
  fi

  http_code="$(
    curl -sS -o "${resp_file}" -w '%{http_code}' \
      -X PATCH "${api_root}" \
      -H "Authorization: Bearer ${sf_access_token}" \
      -H "Content-Type: application/json" \
      --data @"${body_file}"
  )"
  if [[ "${http_code}" == "200" || "${http_code}" == "201" || "${http_code}" == "204" ]]; then
    log "Credential patched (HTTP ${http_code})"
    return 0
  fi
  die "failed to set ${ec_name} credential (HTTP ${http_code})"
}
