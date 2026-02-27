#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
OUT_PATH="${2:-${BASE_DIR}/config/suggestions_label_weights.local.json}"

VALIDATOR="${SCRIPT_DIR}/validate_config.sh"

fail() {
  echo "fetch_label_weights_subconfig: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v curl >/dev/null 2>&1 || fail "curl is required"

"$VALIDATOR" "$CONFIG_PATH" >/dev/null 2>&1 || fail "invalid config: $CONFIG_PATH"

gitlab_base_url="$(jq -r '.gitlab_base_url // "https://gitlab.com"' "$CONFIG_PATH")"
private_token="$(jq -r '.private_token' "$CONFIG_PATH")"
now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
labels_file="${tmp_dir}/labels.jsonl"
: > "$labels_file"

api_paginated_strict() {
  local path="$1"
  shift
  local pages_file="${tmp_dir}/pages_$(date +%s%N)_$RANDOM.jsonl"
  : > "$pages_file"
  local page=1
  while :; do
    local headers="${tmp_dir}/headers_$(date +%s%N)_$RANDOM.txt"
    local body="${tmp_dir}/body_$(date +%s%N)_$RANDOM.json"
    local code
    code="$(curl -sS -L -D "$headers" -o "$body" -w "%{http_code}" \
      --header "PRIVATE-TOKEN: ${private_token}" \
      --get "${gitlab_base_url}/api/v4${path}" \
      --data-urlencode "per_page=100" \
      --data-urlencode "page=${page}" \
      "$@")" || true
    if [[ "$code" != "200" ]]; then
      fail "GitLab API ${path} failed with HTTP ${code}"
    fi
    if ! jq -e 'type == "array"' "$body" >/dev/null 2>&1; then
      fail "Unexpected JSON array response at ${path}"
    fi
    cat "$body" >> "$pages_file"
    local next_page
    next_page="$(awk 'BEGIN{IGNORECASE=1} /^x-next-page:/{gsub("\r","",$2); print $2}' "$headers" | tail -n1)"
    [[ -n "$next_page" ]] || break
    page="$next_page"
  done
  jq -sc 'add // []' "$pages_file"
}

project_ids_json="$(
  api_paginated_strict "/issues" \
    --data-urlencode "scope=assigned_to_me" \
    --data-urlencode "state=all" \
  | jq '[.[].project_id] | map(select(. != null)) | unique'
)"

project_count="$(printf '%s\n' "$project_ids_json" | jq 'length')"
(( project_count > 0 )) || fail "no projects found from assigned issues"

while IFS= read -r project_id; do
  [[ -n "$project_id" ]] || continue
  project_json="$(curl -sS -L \
    --header "PRIVATE-TOKEN: ${private_token}" \
    "${gitlab_base_url}/api/v4/projects/${project_id}")"
  project_path="$(printf '%s\n' "$project_json" | jq -r '.path_with_namespace // "unknown/unknown"')"

  labels_json="$(
    api_paginated_strict "/projects/${project_id}/labels" \
      --data-urlencode "with_counts=false" \
      --data-urlencode "include_ancestor_groups=true"
  )"

  printf '%s\n' "$labels_json" | jq -c \
    --argjson pid "$project_id" \
    --arg ppath "$project_path" '
    .[]
    | {
        project_id: $pid,
        project_path: $ppath,
        id: (.id // null),
        name: (.name // ""),
        key: ((.name // "") | ascii_downcase),
        color: (.color // ""),
        text_color: (.text_color // ""),
        description: (.description // ""),
        priority: (.priority // null)
      }
  ' >> "$labels_file"
done < <(printf '%s\n' "$project_ids_json" | jq -r '.[]')

label_weights_json="$(
  jq -sc '
    def base_weight_from_name($k):
      if ($k | test("critical|blocker|security|sev1|p1")) then 0.55
      elif ($k | test("high|major|p2")) then 0.35
      elif ($k | test("bug|defect")) then 0.25
      elif ($k | test("in progress|ready for testing|qa")) then 0.05
      elif ($k | test("minor|improvement|enhancement|tech debt|chore")) then 0.12
      elif ($k | test("low|nice to have|backlog")) then 0.03
      else 0.10 end;
    def priority_boost($p):
      if $p == null then 0
      elif $p <= 1 then 0.2
      elif $p == 2 then 0.12
      elif $p == 3 then 0.06
      else 0 end;
    map(
      . as $l
      | ($l.key // "") as $k
      | (base_weight_from_name($k)) as $base
      | (priority_boost($l.priority)) as $prio
      | ($base + $prio) as $coef_raw
      | $l + {
          coefficient: (
            if $coef_raw > 1 then 1
            elif $coef_raw < -1 then -1
            else $coef_raw end
          ),
          reason_tags: (
            [
              (if ($k | test("critical|blocker|security|sev1|p1")) then "severity_critical" else empty end),
              (if ($k | test("high|major|p2")) then "severity_high" else empty end),
              (if ($k | test("bug|defect")) then "bug" else empty end),
              (if (.priority != null) then "has_priority" else empty end)
            ]
          )
        }
    )
  ' "$labels_file"
)"

by_key_json="$(
  printf '%s\n' "$label_weights_json" | jq '
    group_by(.key)
    | map({
        key: (.[0].key),
        value: {
          coefficient: ((map(.coefficient) | add) / (length)),
          labels: (map({
            project_id,
            project_path,
            name,
            coefficient,
            priority
          }))
        }
      })
    | from_entries
  '
)"

mkdir -p "$(dirname "$OUT_PATH")"
jq -n \
  --arg generated_at "$now_iso" \
  --arg config_path "$CONFIG_PATH" \
  --argjson projects "$project_ids_json" \
  --argjson labels "$label_weights_json" \
  --argjson by_key "$by_key_json" \
  '{
    generated_at_utc: $generated_at,
    source: {
      mode: "assigned_issue_projects",
      config_path: $config_path,
      project_ids: $projects,
      projects_count: ($projects | length),
      note: "Fetch all project labels for projects derived from issues assigned_to_me (state=all)."
    },
    default_coefficient: 0.10,
    labels: $labels,
    by_key: $by_key
  }' > "$OUT_PATH"

echo "label_weights_file=${OUT_PATH}"
echo "projects_count=${project_count}"
echo "labels_count=$(printf '%s\n' "$label_weights_json" | jq 'length')"
