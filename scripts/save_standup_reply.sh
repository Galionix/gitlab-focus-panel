#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${BASE_DIR}/standup-local/replies"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${DEFAULT_CONFIG_PATH}}"
INPUT_PATH="${1:-}"
CONTEXT_STEM="${2:-}"
TS="$(date +"%Y-%m-%d_%H-%M-%S")"

fail() {
  echo "save_standup_reply: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
mkdir -p "$OUT_DIR"

tmp_json="$(mktemp)"
trap 'rm -f "$tmp_json"' EXIT

if [[ -n "$INPUT_PATH" && "$INPUT_PATH" != "-" ]]; then
  [[ -f "$INPUT_PATH" ]] || fail "input file not found: $INPUT_PATH"
  cp "$INPUT_PATH" "$tmp_json"
else
  cat > "$tmp_json"
fi

jq empty "$tmp_json" >/dev/null 2>&1 || fail "input is not valid JSON"

normalize_issue_catalog_urls() {
  local json_path="$1"
  local context_stem="$2"
  local context_file="${BASE_DIR}/standup-local/context/${context_stem}.md"
  if [[ ! -f "$context_file" ]]; then
    local stem_base
    stem_base="$(printf '%s' "$context_stem" | sed -E 's#^(context_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}).*#\1#')"
    context_file="${BASE_DIR}/standup-local/context/${stem_base}.md"
  fi
  [[ -f "$context_file" ]] || return 0

  local section_json
  section_json="$(sed -n '/^## Per-Issue Activity Raw/,/^## Commits Raw/p' "$context_file" \
    | sed -n '/^```json$/,/^```$/p' | sed '1d;$d')" || true
  [[ -n "${section_json:-}" ]] || return 0
  printf '%s' "$section_json" | jq empty >/dev/null 2>&1 || return 0

  local context_catalog_json
  context_catalog_json="$(printf '%s' "$section_json" | jq -c '
    [
      .[]?
      | .issue as $i
      | {
          ref: ("#" + (($i.iid // 0) | tostring)),
          web_url: ($i.web_url // ""),
          title: ($i.title // ""),
          repo: (
            if (($i.project_path // "") | test("repo-api")) then "апи"
            elif (($i.project_path // "") | test("repo-ui")) then "юай"
            else "unknown" end
          )
        }
      | select(.ref != "#0")
    ]
  ')"

  local base_url="https://gitlab.com"
  if [[ -f "$CONFIG_PATH" ]]; then
    base_url="$(jq -r '.gitlab_base_url // "https://gitlab.com"' "$CONFIG_PATH" 2>/dev/null || echo "https://gitlab.com")"
  fi

  local api_project_path=""
  local ui_project_path=""
  if command -v git >/dev/null 2>&1 && [[ -f "$CONFIG_PATH" ]]; then
    while IFS= read -r repo_row; do
      [[ -n "$repo_row" ]] || continue
      local repo_name repo_path remote project_path
      repo_name="$(printf '%s' "$repo_row" | jq -r '.name // ""')"
      repo_path="$(printf '%s' "$repo_row" | jq -r '.path // ""')"
      [[ -d "$repo_path" ]] || continue
      remote="$(git -C "$repo_path" config --get remote.origin.url 2>/dev/null || true)"
      [[ -n "$remote" ]] || continue
      project_path="$(printf '%s' "$remote" | sed -E 's#^git@gitlab.com:##; s#^https://gitlab.com/##; s#\.git$##')"
      if [[ "$repo_name" == "repo-api" ]]; then
        api_project_path="$project_path"
      elif [[ "$repo_name" == "repo-ui" ]]; then
        ui_project_path="$project_path"
      fi
    done < <(jq -c '.standup.commit_repos // [] | map(select(type=="object"))[]' "$CONFIG_PATH" 2>/dev/null || true)
  fi

  local repo_paths_json
  repo_paths_json="$(jq -nc \
    --arg api "$api_project_path" \
    --arg ui "$ui_project_path" \
    '{api:$api, ui:$ui}')"

  local fixed_json
  fixed_json="$(jq -c \
    --arg base "$base_url" \
    --argjson ctx "$context_catalog_json" \
    --argjson paths "$repo_paths_json" '
    def norm_repo($r):
      ($r // "" | ascii_downcase) as $x
      | if ($x == "апи" or $x == "api" or $x == "repo-api") then "api"
        elif ($x == "юай" or $x == "ui" or $x == "repo-ui") then "ui"
        else "unknown" end;
    def invalid_url($u):
      (($u // "") == "")
      or (($u // "") | test("^https?://gitlab\\.com/?$"));
    def iid_from_ref($r):
      (($r // "") | sub("^#"; "")) as $num
      | if ($num | test("^[0-9]+$")) then $num else "" end;
    def ctx_by_ref($ref):
      (first($ctx[] | select(.ref == $ref)) // {});
    . as $root
    | if (($root.debug.issue_catalog | type) != "array") then $root
      else
        .debug.issue_catalog |= map(
          . as $item
          | ($item.ref // "") as $ref
          | ($item.web_url // "") as $url
          | (ctx_by_ref($ref)) as $ctx_item
          | (norm_repo(($item.repo // $ctx_item.repo // ""))) as $r
          | (iid_from_ref($ref)) as $iid
          | (
              if ($ctx_item.web_url // "") != "" then ($ctx_item.web_url)
              elif ($iid != "" and $r == "api" and ($paths.api // "") != "") then ($base + "/" + $paths.api + "/-/issues/" + $iid)
              elif ($iid != "" and $r == "ui" and ($paths.ui // "") != "") then ($base + "/" + $paths.ui + "/-/issues/" + $iid)
              else "" end
            ) as $resolved
          | if invalid_url($url) and ($resolved != "") then .web_url = $resolved else . end
          | if ((.title // "") == "" and ($ctx_item.title // "") != "") then .title = $ctx_item.title else . end
          | if ((.repo // "") == "" and ($ctx_item.repo // "") != "") then .repo = $ctx_item.repo else . end
        )
      end
  ' "$json_path")"
  printf '%s\n' "$fixed_json" > "$json_path"
}

if [[ -n "$CONTEXT_STEM" ]]; then
  normalize_issue_catalog_urls "$tmp_json" "$CONTEXT_STEM"
fi

if [[ -n "$CONTEXT_STEM" ]]; then
  out_file="${OUT_DIR}/reply_${CONTEXT_STEM}_${TS}.json"
else
  out_file="${OUT_DIR}/reply_${TS}.json"
fi

jq '.' "$tmp_json" > "$out_file"
echo "reply_json=${out_file}"
