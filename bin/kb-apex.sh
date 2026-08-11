#!/usr/bin/env bash
# Knowledge Base helpers (CLI alternative to the Ask Documents LWC).
# Usage:
#   ./bin/kb-apex.sh upload /path/to/your.pdf
#   ./bin/kb-apex.sh ingest              # writes .kb.json
#   ./bin/kb-apex.sh poll                # uses .kb.json (or KB_UUID=)
#   QUESTION='...' ./bin/kb-apex.sh query
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CMD="${1:-}"
KB_STATE="${SAMPLE_ROOT}/.kb.json"

resolve_kb_uuid() {
  if [[ -n "${KB_UUID:-}" ]]; then
    printf '%s' "$KB_UUID"
    return 0
  fi
  if [[ -f "$KB_STATE" ]]; then
    need jq
    local uuid
    uuid="$(jq -r '.knowledgeBaseUuid // empty' "$KB_STATE")"
    [[ -n "$uuid" && "$uuid" != "null" ]] || die "no knowledgeBaseUuid in ${KB_STATE}"
    printf '%s' "$uuid"
    return 0
  fi
  die "set KB_UUID=… or run ./bin/kb-apex.sh ingest first"
}

write_kb_state() {
  need jq
  local uuid="$1"
  [[ -n "$uuid" ]] || die "empty knowledge base uuid from ingest"
  jq -n --arg uuid "$uuid" '{knowledgeBaseUuid: $uuid}' >"$KB_STATE"
  log "Wrote ${KB_STATE} (knowledgeBaseUuid=${uuid})"
}

run_apex_with_kb() {
  local src="$1"
  local uuid
  uuid="$(resolve_kb_uuid)"
  local tmp
  tmp="$(mktemp -t kb_apex.XXXXXX.apex)"
  sed "s|String knowledgeBaseUuid = '[^']*';|String knowledgeBaseUuid = '${uuid}';|" \
    "$src" >"$tmp"
  if [[ -n "${QUESTION:-}" ]]; then
    local q_esc="${QUESTION//\'/\\\'}"
    local tmp2
    tmp2="$(mktemp -t kb_apex.XXXXXX.apex)"
    sed "s|String question = '.*';|String question = '${q_esc}';|" \
      "$tmp" >"$tmp2"
    rm -f "$tmp"
    tmp="$tmp2"
  fi
  trap 'rm -f "'"${tmp}"'"' RETURN
  sf_org apex run --file "$tmp"
}

case "$CMD" in
  upload)
    FILE="${2:-}"
    [[ -n "$FILE" ]] || die "usage: $0 upload /path/to/your.pdf"
    [[ -f "$FILE" ]] || die "file not found: $FILE"
    log "Uploading Salesforce File from $FILE (title=sample)"
    sf_org data create file --file "$FILE" --title sample
    ;;
  ingest)
    need jq
    out="$(sf_org apex run --file "${SCRIPTS_DIR}/apex/ingest_from_file.apex" 2>&1 | tee /dev/stderr)" || {
      printf '%s\n' "$out" >&2
      die "ingest failed"
    }
    uuid="$(printf '%s\n' "$out" | sed -n 's/.*KB uuid=\([0-9a-fA-F-]\{36\}\).*/\1/p' | tail -1)"
    write_kb_state "$uuid"
    ;;
  poll)
    run_apex_with_kb "${SCRIPTS_DIR}/apex/poll_kb.apex"
    ;;
  query)
    run_apex_with_kb "${SCRIPTS_DIR}/apex/query_kb.apex"
    ;;
  *)
    die "usage: $0 {upload|ingest|poll|query}"
    ;;
esac
