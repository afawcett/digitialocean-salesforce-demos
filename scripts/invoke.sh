#!/usr/bin/env bash
# Smoke-test deployed Functions (URLs from doctl; auth from sample .env).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="${1:-Salesforce}"

SECRET=""
if [[ -f "${ROOT}/.env" ]]; then
  SECRET="$(grep -E '^DIGITALOCEAN_FUNCTIONS_WEB_SECRET=' "${ROOT}/.env" | tail -1 | cut -d= -f2- || true)"
fi
[[ -n "${SECRET}" ]] || {
  echo "DIGITALOCEAN_FUNCTIONS_WEB_SECRET missing in .env (needed for X-Require-Whisk-Auth)" >&2
  exit 1
}

AUTH=(-H "X-Require-Whisk-Auth: ${SECRET}")

HELLO="$(doctl serverless functions get sfdemo/hello --url)"
PRODUCTS="$(doctl serverless functions get sfdemo/productCount --url)"
ACCOUNTS="$(doctl serverless functions get sfdemo/accountCount --url)"
OPENAPI="$(doctl serverless functions get sfdemo/openapi --url)"
BASE="${HELLO%/hello}"

echo "==> GET ${HELLO}?name=${NAME}"
curl -sS "${AUTH[@]}" -G "${HELLO}" --data-urlencode "name=${NAME}" | jq .

echo "==> POST ${HELLO}"
curl -sS "${AUTH[@]}" -X POST "${HELLO}" \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"${NAME}\"}" | jq .

echo "==> GET ${PRODUCTS}"
curl -sS "${AUTH[@]}" "${PRODUCTS}" | jq .

echo "==> GET ${ACCOUNTS}"
curl -sS "${AUTH[@]}" "${ACCOUNTS}" | jq .

echo "==> GET ${OPENAPI}"
curl -sS "${AUTH[@]}" "${OPENAPI}" | jq '{openapi, info, servers, paths: (.paths | keys)}'

echo "Package base: ${BASE}"
