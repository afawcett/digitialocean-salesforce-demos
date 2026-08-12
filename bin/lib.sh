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

# Run sf without sample .env SF_* leaking into the CLI.
# .env uses SF_API_VERSION=v67.0 (DO/JWT runtime); the CLI rejects the leading "v".
# Other SF_* keys can also change CLI auth behavior after Salesforce secret-output changes.
sf_cli() {
  env -u SF_API_VERSION -u SF_CLIENT_ID -u SF_PRIVATE_KEY -u SF_USERNAME \
    -u SF_LOGIN_URL -u SF_AUDIENCE -u SF_ORG_ID \
    sf "$@"
}

sf_org() {
  sf_cli "$@" --target-org "${ORG}"
}

# Local auth cache (no live callout). Prefer this over `org display` for username.
resolve_sf_username() {
  need jq
  local alias_or_user="${1:-${ORG}}"
  local user
  user="$(
    sf_cli org list auth --json 2>/dev/null \
      | jq -r --arg a "$alias_or_user" '
          .result[]?
          | select((.alias // "") == $a or (.username // "") == $a)
          | .username
        ' \
      | head -1
  )"
  if [[ -z "${user}" ]]; then
    user="$(
      sf_cli org list --json 2>/dev/null \
        | jq -r --arg a "$alias_or_user" '
            (.result.scratchOrgs // []) + (.result.nonScratchOrgs // [])
            | .[]?
            | select((.alias // "") == $a or (.username // "") == $a)
            | .username // .signupUsername // empty
          ' \
        | head -1
    )"
  fi
  printf '%s' "${user}"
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
  # Prefer auth list / show-access-token (org display may omit secrets).
  sf_instance_url="$(
    sf_cli org list auth --json 2>/dev/null \
      | jq -r --arg a "${ORG}" '
          .result[]?
          | select((.alias // "") == $a or (.username // "") == $a)
          | .instanceUrl
        ' \
      | head -1
  )"
  sf_access_token="$(
    sf_cli org auth show-access-token --target-org "${ORG}" --json 2>/dev/null \
      | jq -r '.result.accessToken // empty' \
      || true
  )"
  # Fallback for older CLI shapes
  if [[ -z "${sf_access_token}" || -z "${sf_instance_url}" ]]; then
    sf_json="$(SF_TEMP_SHOW_SECRETS=true sf_cli org display --target-org "${ORG}" --json 2>/dev/null || true)"
    [[ -z "${sf_access_token}" ]] && sf_access_token="$(jq -r '.result.accessToken // empty' <<<"${sf_json:-{}}")"
    [[ -z "${sf_instance_url}" ]] && sf_instance_url="$(jq -r '.result.instanceUrl // empty' <<<"${sf_json:-{}}")"
  fi
  [[ -n "${sf_access_token}" && -n "${sf_instance_url}" ]] || die "could not resolve Salesforce access token (try: sf org auth show-access-token -o ${ORG})"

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
