#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_PATH="${SCRIPT_DIR}/../config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"

fail() {
  echo "Config validation failed: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
[[ -f "$CONFIG_PATH" ]] || fail "config file not found: $CONFIG_PATH"

jq empty "$CONFIG_PATH" >/dev/null 2>&1 || fail "config is not valid JSON"

jq -e '.private_token | type == "string" and length > 0' "$CONFIG_PATH" >/dev/null \
  || fail "private_token must be a non-empty string"

jq -e 'if has("feed_token") then (.feed_token | type == "string") else true end' "$CONFIG_PATH" >/dev/null \
  || fail "feed_token must be a string when present"

jq -e '(.gitlab_base_url // "https://gitlab.com") | type == "string" and test("^https?://")' "$CONFIG_PATH" >/dev/null \
  || fail "gitlab_base_url must be a valid http(s) URL"

jq -e '(.in_progress_label // "in progress") | type == "string" and length > 0' "$CONFIG_PATH" >/dev/null \
  || fail "in_progress_label must be a non-empty string"

jq -e '(.refresh_seconds // 60) | type == "number" and . >= 10' "$CONFIG_PATH" >/dev/null \
  || fail "refresh_seconds must be a number >= 10"

jq -e '(.max_items // 8) | type == "number" and . >= 1 and . <= 50' "$CONFIG_PATH" >/dev/null \
  || fail "max_items must be a number in range [1, 50]"

jq -e '(.enable_work_hours_gate // true) | type == "boolean"' "$CONFIG_PATH" >/dev/null \
  || fail "enable_work_hours_gate must be boolean"

jq -e '(.workdays // [1,2,3,4,5]) | type == "array" and all(.[]; type == "number" and . >= 1 and . <= 7)' "$CONFIG_PATH" >/dev/null \
  || fail "workdays must be an array of day numbers [1..7]"

jq -e '(.workday_start // "10:00") | type == "string" and test("^[0-2][0-9]:[0-5][0-9]$")' "$CONFIG_PATH" >/dev/null \
  || fail "workday_start must match HH:MM"

jq -e '(.workday_end // "19:00") | type == "string" and test("^[0-2][0-9]:[0-5][0-9]$")' "$CONFIG_PATH" >/dev/null \
  || fail "workday_end must match HH:MM"

jq -e '(.qa_handoff.assignee_username // .team.qa_username // "qa-user") | type == "string" and length > 0' "$CONFIG_PATH" >/dev/null \
  || fail "qa_handoff.assignee_username must be a non-empty string"

jq -e '(.qa_handoff.target_label // "Ready for Testing") | type == "string" and length > 0' "$CONFIG_PATH" >/dev/null \
  || fail "qa_handoff.target_label must be a non-empty string"

jq -e '
  if has("standup") and (.standup | type != "object") then false
  elif (.standup.commit_repos? == null) then true
  else
    (.standup.commit_repos | type == "array")
    and all(.standup.commit_repos[];
      (type == "string" and length > 0)
      or
      (type == "object"
        and (.path | type == "string" and length > 0)
        and ((.name? == null) or (.name | type == "string"))
      )
    )
  end
' "$CONFIG_PATH" >/dev/null \
  || fail "standup.commit_repos must be an array of repo paths or {path,name}"

jq -e '
  if (.standup.commit_author_emails? == null) then true
  else
    (.standup.commit_author_emails | type == "array")
    and all(.standup.commit_author_emails[]; type == "string" and length > 0)
  end
' "$CONFIG_PATH" >/dev/null \
  || fail "standup.commit_author_emails must be an array of non-empty strings"

jq -e '
  if (.standup.user_aliases? == null) then true
  else
    (.standup.user_aliases | type == "object")
    and all(.standup.user_aliases | to_entries[]; (.key | type == "string" and length > 0) and (.value | type == "string" and length > 0))
  end
' "$CONFIG_PATH" >/dev/null \
  || fail "standup.user_aliases must be an object of non-empty string values"

jq -e '
  if (.standup.repo_aliases? == null) then true
  else
    (.standup.repo_aliases | type == "object")
    and all(.standup.repo_aliases | to_entries[]; (.key | type == "string" and length > 0) and (.value | type == "string" and length > 0))
  end
' "$CONFIG_PATH" >/dev/null \
  || fail "standup.repo_aliases must be an object of non-empty string values"

jq -e '
  if has("suggestions") and (.suggestions | type != "object") then false
  elif (.suggestions.default_top_n? != null and ((.suggestions.default_top_n | type != "number") or (.suggestions.default_top_n < 1) or (.suggestions.default_top_n > 100))) then false
  elif (.suggestions.max_candidates_for_llm? != null and ((.suggestions.max_candidates_for_llm | type != "number") or (.suggestions.max_candidates_for_llm < 1) or (.suggestions.max_candidates_for_llm > 100))) then false
  elif (.suggestions.max_top_n? != null and ((.suggestions.max_top_n | type != "number") or (.suggestions.max_top_n < 1) or (.suggestions.max_top_n > 100))) then false
  elif (.suggestions.model? != null and (.suggestions.model | type != "string")) then false
  else true end
' "$CONFIG_PATH" >/dev/null \
  || fail "suggestions config is invalid (check default_top_n/max_candidates_for_llm/max_top_n/model)"

echo "Config is valid: $CONFIG_PATH"
