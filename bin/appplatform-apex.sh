#!/usr/bin/env bash
# DigitalOcean App Platform KB agent chat helpers.
# Usage:
#   ./bin/appplatform-apex.sh deploy   # docker build/push + create/update app + secrets
#   ./bin/appplatform-apex.sh connect  # sync NC/CSP, generate ES, deploy SF metadata, ChatSecret
#   ./bin/appplatform-apex.sh open     # open Ask via App Platform tab
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CMD="${1:-}"
APP_DIR="${SAMPLE_ROOT}/applications/appplatform-kbchat"
SPEC="${APP_DIR}/.do/app.yaml"
APP_NAME="${APP_NAME:-sf-kb-app-chat}"
NC_FILE="${FORCE_APP}/main/default/namedCredentials/DigitalOcean_AppPlatform_KbChat.namedCredential-meta.xml"
CSP_FILE="${FORCE_APP}/main/default/cspTrustedSites/DigitalOcean_AppPlatform_KbChat.cspTrustedSite-meta.xml"

# DOCR registry name (not the full endpoint). Prefer DOCR_REGISTRY; else the account's registry.
resolve_docr_registry() {
  local name
  name="${DOCR_REGISTRY:-}"
  if [[ -z "${name}" ]]; then
    name="$(load_env_var DOCR_REGISTRY)"
  fi
  if [[ -z "${name}" ]]; then
    need doctl
    name="$(doctl registry get --format Name --no-header 2>/dev/null | head -1 | tr -d '[:space:]')"
  fi
  [[ -n "${name}" && "${name}" != "YOUR_DOCR_REGISTRY" ]] \
    || die "DOCR_REGISTRY required — set it in .env, or create a Container Registry (doctl registry create <name>)"
  printf '%s' "${name}"
}

ensure_app_deps() {
  need npm
  if [[ ! -d "${APP_DIR}/node_modules" ]]; then
    log "npm ci (applications/appplatform-kbchat)"
    npm ci --prefix "${APP_DIR}"
  fi
}

resolve_app_id() {
  doctl apps list --format ID,Spec.Name --no-header | awk -v n="${APP_NAME}" '$2==n {print $1; exit}'
}

resolve_app_url() {
  if [[ -n "${APP_URL:-}" ]]; then
    printf '%s' "${APP_URL%/}"
    return
  fi
  local from_env
  from_env="$(load_env_var PUBLIC_BASE_URL)"
  if [[ -n "${from_env}" && "${from_env}" != *REPLACE_AFTER_DEPLOY* ]]; then
    printf '%s' "${from_env%/}"
    return
  fi
  need doctl
  local app_id
  app_id="${APP_ID:-$(resolve_app_id)}"
  [[ -n "${app_id}" ]] || die "could not find App Platform app ${APP_NAME} — deploy first or set APP_URL"
  local live_url
  live_url="$(doctl apps get "${app_id}" --format DefaultIngress --no-header 2>/dev/null || true)"
  if [[ -z "${live_url}" || "${live_url}" == "<nil>" ]]; then
    live_url="$(doctl apps get "${app_id}" --format LiveURL --no-header 2>/dev/null || true)"
  fi
  [[ -n "${live_url}" && "${live_url}" != "<nil>" ]] || die "app ${app_id} has no live URL yet — wait for deploy"
  printf '%s' "${live_url%/}"
}

sync_url_into_metadata() {
  local base_url="$1"
  log "Named Credential + CSP URL ← ${base_url}"
  APP_BASE="${base_url}" NC_FILE="${NC_FILE}" CSP_FILE="${CSP_FILE}" node <<'NODE'
const { readFileSync, writeFileSync } = require('node:fs')
const url = process.env.APP_BASE
const ncPath = process.env.NC_FILE
const cspPath = process.env.CSP_FILE

const nc = readFileSync(ncPath, 'utf8')
const ncRe =
  /(<parameterName>Url<\/parameterName>\s*<parameterType>Url<\/parameterType>\s*<parameterValue>)[^<]+/
if (!ncRe.test(nc)) {
  console.error('Could not find Url parameterValue in Named Credential metadata')
  process.exit(1)
}
const ncNext = nc.replace(ncRe, `$1${url}`)
if (ncNext !== nc) writeFileSync(ncPath, ncNext)

const csp = readFileSync(cspPath, 'utf8')
const cspRe = /(<endpointUrl>)[^<]+/
if (!cspRe.test(csp)) {
  console.error('Could not find endpointUrl in CSP Trusted Site metadata')
  process.exit(1)
}
const cspNext = csp.replace(cspRe, `$1${url}`)
if (cspNext !== csp) writeFileSync(cspPath, cspNext)
NODE
}

upsert_dotenv_key() {
  local key="$1"
  local value="$2"
  need node
  KEY="$key" VALUE="$value" ENV_FILE="${ENV_FILE}" node <<'NODE'
const { readFileSync, writeFileSync, existsSync } = require('node:fs')
const path = process.env.ENV_FILE
const key = process.env.KEY
const value = process.env.VALUE
const lines = existsSync(path) ? readFileSync(path, 'utf8').split(/\r?\n/) : []
if (lines.length && lines[lines.length - 1] === '') lines.pop()
let found = false
const out = lines.map((line) => {
  if (line.startsWith(`${key}=`)) {
    found = true
    return `${key}=${value}`
  }
  return line
})
if (!found) out.push(`${key}=${value}`)
writeFileSync(path, `${out.join('\n')}\n`)
NODE
}

cmd_deploy() {
  need doctl
  need docker
  need jq
  need curl
  [[ -f "${ENV_FILE}" ]] || die "missing ${ENV_FILE} — copy env.example and fill values"
  [[ -f "${SPEC}" ]] || die "missing ${SPEC}"

  export_dotenv

  local chat api_token inference sf_client sf_key
  chat="${CHAT_SHARED_SECRET:-}"
  # Same PAT as §3 (configure-do-credentials) — optional DIGITALOCEAN_INFERENCE_KEY override.
  api_token="${DIGITALOCEAN_API_TOKEN:-${DIGITALOCEAN_TOKEN:-$(resolve_do_token)}}"
  inference="${DIGITALOCEAN_INFERENCE_KEY:-${api_token}}"
  sf_client="${SF_CLIENT_ID:-}"
  sf_key="${SF_PRIVATE_KEY:-}"

  [[ -n "${chat}" ]] || die "CHAT_SHARED_SECRET required in .env — see §7.1"
  [[ -n "${api_token}" ]] || die "DIGITALOCEAN_TOKEN required (same token as §3 / doctl auth)"
  [[ -n "${sf_client}" ]] || die "SF_CLIENT_ID missing — run ./bin/functions-apex.sh init first"
  [[ -n "${sf_key}" ]] || die "SF_PRIVATE_KEY missing — run ./bin/functions-apex.sh init first"
  # bootstrap-eca-jwt may store PEM with literal \n escapes — App Platform needs real newlines
  if [[ "${sf_key}" == *'\\n'* ]]; then
    sf_key="${sf_key//\\n/$'\n'}"
  fi

  local docr_registry image_repo image_ref
  docr_registry="$(resolve_docr_registry)"
  image_repo="${docr_registry}/${APP_NAME}"
  image_ref="registry.digitalocean.com/${image_repo}:latest"
  upsert_dotenv_key DOCR_REGISTRY "${docr_registry}"

  log "doctl registry login"
  doctl registry login

  log "docker build ${image_ref}"
  docker build --platform linux/amd64 -t "${image_ref}" "${APP_DIR}"

  log "docker push ${image_ref}"
  docker push "${image_ref}"

  # Keep app.yaml registry in sync with the resolved DOCR name
  REGISTRY="${docr_registry}" REPO="${APP_NAME}" SPEC="${SPEC}" node <<'NODE'
const { readFileSync, writeFileSync } = require('node:fs')
const path = process.env.SPEC
let text = readFileSync(path, 'utf8')
text = text.replace(/^( {6}registry: ).+$/m, `$1${process.env.REGISTRY}`)
text = text.replace(/^( {6}repository: ).+$/m, `$1${process.env.REPO}`)
writeFileSync(path, text)
NODE

  local app_id
  app_id="$(resolve_app_id)"
  if [[ -z "${app_id}" ]]; then
    log "Creating App Platform app ${APP_NAME}"
    app_id="$(doctl apps create --spec "${SPEC}" --format ID --no-header)"
    [[ -n "${app_id}" ]] || die "doctl apps create failed"
  else
    log "Updating App Platform app ${app_id} (${APP_NAME})"
    doctl apps update "${app_id}" --spec "${SPEC}" >/dev/null
  fi

  local public_url
  public_url="$(doctl apps get "${app_id}" --format DefaultIngress --no-header 2>/dev/null || true)"
  if [[ -z "${public_url}" || "${public_url}" == "<nil>" ]]; then
    public_url="$(doctl apps get "${app_id}" --format LiveURL --no-header 2>/dev/null || true)"
  fi
  if [[ -z "${public_url}" || "${public_url}" == "<nil>" ]]; then
    public_url="${PUBLIC_BASE_URL:-https://REPLACE_AFTER_DEPLOY.ondigitalocean.app}"
  fi
  public_url="${public_url%/}"

  local do_api_token
  do_api_token="$(resolve_do_token)"

  log "Merging runtime secrets into app spec"
  local spec_json updated_spec http_code
  spec_json="$(curl -sS "https://api.digitalocean.com/v2/apps/${app_id}" \
    -H "Authorization: Bearer ${do_api_token}" \
    -H "Accept: application/json")"

  updated_spec="$(
    jq -c \
      --arg chat "${chat}" \
      --arg pat "${api_token}" \
      --arg inf "${inference}" \
      --arg sfclient "${sf_client}" \
      --arg sfkey "${sf_key}" \
      --arg pub "${public_url}" \
      --arg login "${SF_LOGIN_URL:-https://test.salesforce.com}" \
      --arg aud "${SF_AUDIENCE:-https://test.salesforce.com}" \
      --arg apiver "${SF_API_VERSION:-v67.0}" \
      --arg model "${AGENT_MODEL:-mistral-3-14B}" \
      --arg tag "${APP_TAG:-sf-file-chat}" \
      '
      .app.spec as $spec
      | ($spec.services // []) as $services
      | ($services | map(
          if .name == "web" then
            .envs = [
              {key:"CHAT_SHARED_SECRET", scope:"RUN_TIME", type:"SECRET", value:$chat},
              {key:"DIGITALOCEAN_API_TOKEN", scope:"RUN_TIME", type:"SECRET", value:$pat},
              {key:"DIGITALOCEAN_INFERENCE_KEY", scope:"RUN_TIME", type:"SECRET", value:$inf},
              {key:"SF_CLIENT_ID", scope:"RUN_TIME", type:"SECRET", value:$sfclient},
              {key:"SF_PRIVATE_KEY", scope:"RUN_TIME", type:"SECRET", value:$sfkey},
              {key:"SF_LOGIN_URL", scope:"RUN_TIME", type:"GENERAL", value:$login},
              {key:"SF_AUDIENCE", scope:"RUN_TIME", type:"GENERAL", value:$aud},
              {key:"SF_API_VERSION", scope:"RUN_TIME", type:"GENERAL", value:$apiver},
              {key:"PUBLIC_BASE_URL", scope:"RUN_TIME", type:"GENERAL", value:$pub},
              {key:"AGENT_MODEL", scope:"RUN_TIME", type:"GENERAL", value:$model},
              {key:"APP_TAG", scope:"RUN_TIME", type:"GENERAL", value:$tag}
            ]
          else . end
        )) as $next
      | $spec | .services = $next
      ' <<<"${spec_json}"
  )"

  http_code="$(
    curl -sS -o /tmp/do-app-put.json -w '%{http_code}' \
      -X PUT "https://api.digitalocean.com/v2/apps/${app_id}" \
      -H "Authorization: Bearer ${do_api_token}" \
      -H "Content-Type: application/json" \
      -H "Accept: application/json" \
      --data "{\"spec\": ${updated_spec}}"
  )"
  [[ "${http_code}" == "200" || "${http_code}" == "202" ]] || die "secret update failed HTTP ${http_code}: $(cat /tmp/do-app-put.json)"

  if [[ "${public_url}" != *REPLACE_AFTER_DEPLOY* ]]; then
    upsert_dotenv_key PUBLIC_BASE_URL "${public_url}"
  fi

  log "App ID: ${app_id}"
  log "PUBLIC_BASE_URL: ${public_url}"
  log "Deploy kicked off — when live URL is ready, run: ./bin/appplatform-apex.sh connect"
}

cmd_connect() {
  need sf
  need node
  need jq
  need curl
  [[ -f "${ENV_FILE}" ]] || die "missing ${ENV_FILE}"
  ensure_app_deps

  local base_url secret
  base_url="$(resolve_app_url)"
  secret="${CHAT_SHARED_SECRET:-$(load_env_var CHAT_SHARED_SECRET)}"
  [[ -n "${secret}" ]] || die "CHAT_SHARED_SECRET missing — set it in .env"

  upsert_dotenv_key PUBLIC_BASE_URL "${base_url}"
  sync_url_into_metadata "${base_url}"

  log "Generating External Service metadata"
  (cd "${APP_DIR}" && npm run generate-external-service)

  log "Deploying App Platform Salesforce metadata"
  sf_org project deploy start \
    --source-dir "${FORCE_APP}/main/default/externalCredentials/DigitalOcean_AppPlatform_KbChat.externalCredential-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/namedCredentials/DigitalOcean_AppPlatform_KbChat.namedCredential-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/externalServiceRegistrations/DigitalOceanAppPlatformKbChat.externalServiceRegistration-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/classes/DigitalOceanAppPlatformKbChatController.cls" \
    --source-dir "${FORCE_APP}/main/default/classes/DigitalOceanAppPlatformKbChatController.cls-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/lwc/doKbAppChat" \
    --source-dir "${FORCE_APP}/main/default/tabs/Do_KB_App_Chat.tab-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/applications/DigitalOcean_KB_App_Chat.app-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/cspTrustedSites/DigitalOcean_AppPlatform_KbChat.cspTrustedSite-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/permissionsets/DigitalOcean_AppPlatform_KbChat_Access.permissionset-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/staticresources/marked.js" \
    --source-dir "${FORCE_APP}/main/default/staticresources/marked.resource-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/applications/DigitalOcean_Knowledge_Base.app-meta.xml" \
    --source-dir "${FORCE_APP}/main/default/permissionsets/DigitalOcean_KB_Access.permissionset-meta.xml" \
    --wait 30

  upsert_ec_token "DigitalOcean_AppPlatform_KbChat" "DigitalOceanAppPlatformKbChat" "${secret}"

  log "Assigning DigitalOcean_AppPlatform_KbChat_Access + DigitalOcean_KB_Access"
  sf_org org assign permset --name DigitalOcean_AppPlatform_KbChat_Access || true
  sf_org org assign permset --name DigitalOcean_KB_Access || true

  log "Done — open Document Q&A / Ask via App Platform, or: ./bin/appplatform-apex.sh open"
}

cmd_open() {
  need sf
  sf_org org open --path /lightning/n/Do_KB_App_Chat
}

case "$CMD" in
  deploy) cmd_deploy ;;
  connect) cmd_connect ;;
  open) cmd_open ;;
  *) die "usage: $0 {deploy|connect|open}" ;;
esac
