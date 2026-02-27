#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
TOP_N="${2:-5}"
MODEL="${SUGGESTIONS_MODEL:-$(jq -r '.suggestions.model // "gpt-5.3-codex"' "$CONFIG_PATH" 2>/dev/null || echo "gpt-5.3-codex")}"

COLLECT_SCRIPT="${SCRIPT_DIR}/collect_suggestions_context.sh"
SAVE_SCRIPT="${SCRIPT_DIR}/save_suggestions_reply.sh"
PROMPT_FILE="${BASE_DIR}/suggestions_prompt_template.md"
REPLIES_DIR="${BASE_DIR}/sources/suggestions/replies"

fail() {
  echo "run_suggestions_pipeline: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v curl >/dev/null 2>&1 || fail "curl is required"
[[ -f "$PROMPT_FILE" ]] || fail "prompt file not found: $PROMPT_FILE"

if [[ "$TOP_N" != "all" && "$TOP_N" != "*" ]]; then
  [[ "$TOP_N" =~ ^[0-9]+$ ]] || fail "top_n must be integer or 'all'"
  (( TOP_N >= 1 && TOP_N <= 100 )) || fail "top_n must be in [1..100] or 'all'"
fi

[[ -n "${OPENAI_API_KEY:-}" ]] || fail "OPENAI_API_KEY is not set"

mkdir -p "$REPLIES_DIR"

collect_out="$("$COLLECT_SCRIPT" "$CONFIG_PATH" "$TOP_N")"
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
