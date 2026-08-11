#!/usr/bin/env bash
# Batch Inference helpers.
# Usage: ./bin/batch-apex.sh {spaces|submit|poll|apply}
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CMD="${1:-}"

# Probe Inference API for account Spaces hosts, then deploy Remote Site Settings.
# (doctl has no batches subcommand — token from doctl auth / DIGITALOCEAN_TOKEN.)
configure_spaces_rss() {
  need curl
  need jq
  need sf
  local token upload_url input_base output_base
  token="$(resolve_do_token)"
  [[ -n "$token" ]] || die "empty DigitalOcean token"

  log "POST /v1/batches/files (probe Spaces upload host)"
  upload_url="$(
    curl -sS -X POST 'https://inference.do-ai.run/v1/batches/files' \
      -H "Authorization: Bearer ${token}" \
      -H 'Content-Type: application/json' \
      -d '{"file_name":"sf-do-sample-probe.jsonl"}' \
      | jq -r '.upload_url // empty'
  )"
  [[ -n "$upload_url" ]] || die "file intent missing upload_url"

  input_base="$(jq -rn --arg u "$upload_url" '$u | capture("(?<b>https://[^/?#]+)").b')"
  output_base="${input_base/genai-batch-inference-input/genai-batch-inference-output}"
  [[ "$output_base" != "$input_base" ]] || die "could not derive output Spaces host from ${input_base}"

  export DIGITALOCEAN_BATCH_SPACES_CONFIGURED=true
  export DIGITALOCEAN_BATCH_INPUT_SPACES_URL="$input_base"
  export DIGITALOCEAN_BATCH_OUTPUT_SPACES_URL="$output_base"
  log "input  ${DIGITALOCEAN_BATCH_INPUT_SPACES_URL}"
  log "output ${DIGITALOCEAN_BATCH_OUTPUT_SPACES_URL}"

  sf_org project deploy start \
    --metadata RemoteSiteSetting:DO_Batch_Input_Spaces \
    --metadata RemoteSiteSetting:DO_Batch_Output_Spaces \
    --ignore-conflicts \
    --wait 10
}

case "$CMD" in
  spaces)
    configure_spaces_rss
    ;;
  submit)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/batch_submit.apex"
    ;;
  poll)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/batch_poll.apex"
    ;;
  apply)
    sf_org apex run --file "${SCRIPTS_DIR}/apex/batch_apply_results.apex"
    ;;
  *)
    die "usage: $0 {spaces|submit|poll|apply}"
    ;;
esac
