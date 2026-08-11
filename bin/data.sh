#!/usr/bin/env bash
# Deploy (optional) + import demo Product2 + Customer_Feedback__c seed data.
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

DEPLOY="${DEPLOY:-0}"
ASSIGN_PERMSET="${ASSIGN_PERMSET:-1}"
CLEAN="${CLEAN:-0}"
DATA_DIR="${SAMPLE_ROOT}/data"
CLEAN_APEX="${SCRIPTS_DIR}/apex/clean-demo-data.apex"

need sf
[[ -f "${DATA_DIR}/plan.json" ]] || die "missing ${DATA_DIR}/plan.json"

if [[ "$DEPLOY" == "1" ]]; then
  log "Deploying force-app → ${ORG}"
  sf_org project deploy start --source-dir "$FORCE_APP" --wait 30
fi

if [[ "$ASSIGN_PERMSET" == "1" ]]; then
  log "Assigning Customer_Feedback_Access"
  sf_org org assign permset --name Customer_Feedback_Access || true
fi

if [[ "$CLEAN" == "1" ]]; then
  log "Cleaning previously seeded demo records (External_Id__c prefixes prod-/fb-)"
  sf_org apex run --file "$CLEAN_APEX"
fi

log "Importing tree data from ${DATA_DIR}/plan.json"
sf_org data import tree --plan "${DATA_DIR}/plan.json"

log "Verifying counts"
sf_org data query \
  --query "SELECT COUNT(Id) cnt FROM Product2 WHERE External_Id__c LIKE 'prod-%'" \
  --result-format human
sf_org data query \
  --query "SELECT COUNT(Id) cnt FROM Customer_Feedback__c WHERE External_Id__c LIKE 'fb-%'" \
  --result-format human

log "Done. Re-run with CLEAN=1 to delete seeded rows before re-import."
