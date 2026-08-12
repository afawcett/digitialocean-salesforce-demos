#!/usr/bin/env bash
# DigitalOcean Functions helpers.
# Usage:
#   ./bin/functions-apex.sh init      # Salesforce JWT auth + local deps for deploy
#   ./bin/functions-apex.sh deploy    # doctl serverless deploy (reads .env)
#   ./bin/functions-apex.sh connect   # connect Salesforce to deployed Functions
#   ./bin/functions-apex.sh hello|accounts|products
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CMD="${1:-}"
NC_FILE="${FORCE_APP}/main/default/namedCredentials/DigitalOcean_Functions.namedCredential-meta.xml"

ensure_sample_deps() {
  need npm
  if [[ ! -d "${SAMPLE_ROOT}/node_modules" ]]; then
    log "npm install (sample root)"
    npm install --prefix "${SAMPLE_ROOT}"
  fi
}

ensure_product_count_deps() {
  need npm
  local dir="${FUNCTIONS_DIR}/packages/sfdemo/productCount"
  [[ -f "${dir}/package.json" ]] || return 0
  if [[ ! -d "${dir}/node_modules" ]]; then
    log "npm ci (productCount)"
    npm ci --omit=dev --prefix "${dir}"
  fi
}

sync_named_credential_url() {
  need doctl
  local hello_url package_base
  hello_url="$(doctl serverless functions get sfdemo/hello --url)"
  [[ -n "${hello_url}" ]] || die "could not resolve sfdemo/hello URL — deploy Functions first"
  package_base="${hello_url%/hello}"
  [[ "${package_base}" != "${hello_url}" ]] || die "unexpected function URL: ${hello_url}"

  log "Named Credential URL ← ${package_base}"
  PACKAGE_BASE="${package_base}" NC_FILE="${NC_FILE}" node <<'NODE'
const { readFileSync, writeFileSync } = require('node:fs')
const path = process.env.NC_FILE
const url = process.env.PACKAGE_BASE
const text = readFileSync(path, 'utf8')
const re =
  /(<parameterName>Url<\/parameterName>\s*<parameterType>Url<\/parameterType>\s*<parameterValue>)[^<]+/
if (!re.test(text)) {
  console.error('Could not find Url parameterValue in Named Credential metadata')
  process.exit(1)
}
const next = text.replace(re, `$1${url}`)
if (next !== text) writeFileSync(path, next)
NODE
}

sync_web_secret() {
  need jq
  need curl
  local secret
  secret="${DIGITALOCEAN_FUNCTIONS_WEB_SECRET:-$(load_env_var DIGITALOCEAN_FUNCTIONS_WEB_SECRET)}"
  [[ -n "${secret}" ]] || die "DIGITALOCEAN_FUNCTIONS_WEB_SECRET missing — set it in .env"

  local sf_json sf_access_token sf_instance_url body_file resp_file http_code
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
  if [[ -z "${sf_access_token}" || -z "${sf_instance_url}" ]]; then
    local sf_json
    sf_json="$(SF_TEMP_SHOW_SECRETS=true sf_cli org display --target-org "${ORG}" --json 2>/dev/null || true)"
    [[ -z "${sf_access_token}" ]] && sf_access_token="$(jq -r '.result.accessToken // empty' <<<"${sf_json:-{}}")"
    [[ -z "${sf_instance_url}" ]] && sf_instance_url="$(jq -r '.result.instanceUrl // empty' <<<"${sf_json:-{}}")"
  fi
  [[ -n "${sf_access_token}" && -n "${sf_instance_url}" ]] || die "could not resolve Salesforce access token (try: sf org auth show-access-token -o ${ORG})"

  body_file="$(mktemp)"
  resp_file="$(mktemp)"
  trap 'rm -f "'"${body_file}"'" "'"${resp_file}"'"' RETURN

  jq -n --arg secret "$secret" '{
    externalCredential: "DigitalOcean_Functions",
    principalName: "DigitalOceanFunctions",
    principalType: "NamedPrincipal",
    authenticationProtocol: "Custom",
    credentials: {
      WebSecret: { value: $secret, encrypted: true }
    }
  }' >"${body_file}"

  local api_root="${sf_instance_url}/services/data/v67.0/named-credentials/credential"
  log "External Credential WebSecret ← DIGITALOCEAN_FUNCTIONS_WEB_SECRET"
  http_code="$(
    curl -sS -o "${resp_file}" -w '%{http_code}' \
      -X POST "${api_root}" \
      -H "Authorization: Bearer ${sf_access_token}" \
      -H "Content-Type: application/json" \
      --data @"${body_file}"
  )"
  if [[ "${http_code}" == "200" || "${http_code}" == "201" ]]; then
    log "WebSecret created (HTTP ${http_code})"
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
    log "WebSecret patched (HTTP ${http_code})"
    return 0
  fi
  die "failed to set WebSecret (HTTP ${http_code})"
}

case "$CMD" in
  init)
    need sf
    need node
    ensure_sample_deps
    ensure_product_count_deps
    log "Deploying External Client App + permission set"
    sf_org project deploy start \
      --metadata Settings:ExternalClientApp \
      --metadata ExternalClientApplication:DigitalOcean_Functions \
      --metadata PermissionSet:DigitalOcean_Functions_Integration \
      --ignore-conflicts \
      --wait 30
    log "Configuring JWT auth → .env"
    SF_TARGET_ORG="${ORG}" node "${SCRIPTS_DIR}/bootstrap-eca-jwt.mjs"
    ;;
  deploy)
    need doctl
    [[ -f "${ENV_FILE}" ]] || die "missing ${ENV_FILE} — copy env.example and fill values"
    [[ -n "$(load_env_var DIGITALOCEAN_FUNCTIONS_WEB_SECRET)" ]] || die "DIGITALOCEAN_FUNCTIONS_WEB_SECRET missing in .env"
    [[ -n "$(load_env_var SF_CLIENT_ID)" ]] || die "SF_CLIENT_ID missing — run ./bin/functions-apex.sh init first"
    ensure_product_count_deps
    log "doctl serverless deploy functions --env .env"
    doctl serverless deploy "${FUNCTIONS_DIR}" --env "${ENV_FILE}"
    ;;
  connect)
    need sf
    need node
    ensure_sample_deps
    sync_named_credential_url
    log "Generating External Service metadata"
    node "${SCRIPTS_DIR}/generate-external-service.mjs"
    log "Deploying Named Credential + External Service"
    sf_org project deploy start \
      --metadata ExternalCredential:DigitalOcean_Functions \
      --metadata NamedCredential:DigitalOcean_Functions \
      --metadata ExternalServiceRegistration:DigitalOceanFunctions \
      --ignore-conflicts \
      --wait 30
    sync_web_secret
    log "Assigning DigitalOcean_Functions_Integration"
    sf_org org assign permset --name DigitalOcean_Functions_Integration || true
    ;;
  hello)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/hello.apex"
    ;;
  products)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/product_count.apex"
    ;;
  accounts)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/account_count.apex"
    ;;
  *)
    die "usage: $0 {init|deploy|connect|hello|accounts|products}"
    ;;
esac
