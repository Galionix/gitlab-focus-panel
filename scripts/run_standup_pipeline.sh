#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
DAYS="${2:-1}"
MODEL="${STANDUP_MODEL:-$(jq -r '.standup.model // "gpt-5.3-codex"' "$CONFIG_PATH" 2>/dev/null || echo "gpt-5.3-codex")}"
LOOKBACK_HOURS=$(( DAYS * 24 ))

COLLECT_SCRIPT="${SCRIPT_DIR}/collect_standup_context.sh"
SAVE_SCRIPT="${SCRIPT_DIR}/save_standup_reply.sh"
PROMPT_FILE="${BASE_DIR}/standup_prompt_template.md"
REPLIES_DIR="${BASE_DIR}/standup-local/replies"

fail() {
  echo "run_standup_pipeline: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v curl >/dev/null 2>&1 || fail "curl is required"
[[ -f "$PROMPT_FILE" ]] || fail "prompt file not found: $PROMPT_FILE"

[[ "$DAYS" =~ ^[0-9]+$ ]] || fail "days must be integer"
(( DAYS >= 1 && DAYS <= 30 )) || fail "days must be in [1..30]"

[[ -n "${OPENAI_API_KEY:-}" ]] || fail "OPENAI_API_KEY is not set"

mkdir -p "$REPLIES_DIR"

collect_out="$("$COLLECT_SCRIPT" "$CONFIG_PATH" "$LOOKBACK_HOURS")"
context_md="$(printf '%s\n' "$collect_out" | sed -n 's/^context_md=//p' | head -n1)"
[[ -n "$context_md" ]] || fail "context path was not returned"
[[ -f "$context_md" ]] || fail "context file not found: $context_md"

context_stem="$(basename "$context_md" .md)"
ts="$(date +"%Y-%m-%d_%H-%M-%S")"
raw_out="${REPLIES_DIR}/openai_raw_${context_stem}_${ts}.json"

tmp_req="$(mktemp)"
tmp_text="$(mktemp)"
trap 'rm -f "$tmp_req" "$tmp_text"' EXIT

jq -n \
  --arg model "$MODEL" \
  --arg input "$(cat "$PROMPT_FILE")

----- CONTEXT START -----
$(cat "$context_md")
----- CONTEXT END -----" \
  '{model:$model,input:$input}' > "$tmp_req"

curl -sS https://api.openai.com/v1/responses \
  -H "Authorization: Bearer ${OPENAI_API_KEY}" \
  -H "Content-Type: application/json" \
  -d @"$tmp_req" > "$raw_out"

err_msg="$(jq -r '.error.message // empty' "$raw_out" 2>/dev/null || true)"
[[ -z "$err_msg" ]] || fail "OpenAI error: $err_msg"

jq -r '.output[] | select(.type=="message" and .role=="assistant") | .content[] | select(.type=="output_text") | .text' "$raw_out" > "$tmp_text"
jq empty "$tmp_text" >/dev/null 2>&1 || fail "model output is not valid JSON"

save_out="$("$SAVE_SCRIPT" "$tmp_text" "$context_stem")"
reply_json="$(printf '%s\n' "$save_out" | sed -n 's/^reply_json=//p' | head -n1)"
[[ -n "$reply_json" ]] || fail "reply path was not returned"

echo "context_md=${context_md}"
echo "reply_json=${reply_json}"
echo "raw_json=${raw_out}"
