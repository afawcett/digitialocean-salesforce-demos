#!/usr/bin/env bash
# Populate DigitalOcean_Platform + DigitalOcean_Inference External Credential Tokens.
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

need sf
token="$(resolve_do_token)"
[[ -n "$token" ]] || die "empty DigitalOcean token"

upsert_ec_token "DigitalOcean_Platform" "DigitalOceanPlatform" "$token"
upsert_ec_token "DigitalOcean_Inference" "DigitalOceanInference" "$token"

log "Assigning DigitalOcean_KB_Access + Customer_Feedback_Access (idempotent)"
sf_org org assign permset --name DigitalOcean_KB_Access || true
sf_org org assign permset --name Customer_Feedback_Access || true

log "Done."
