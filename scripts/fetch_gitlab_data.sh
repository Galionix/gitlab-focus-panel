#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_PATH="${SCRIPT_DIR}/../config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
VALIDATOR="${SCRIPT_DIR}/validate_config.sh"

error_payload() {
  local msg="$1"
  jq -nc --arg m "$msg" '{state:"error", in_progress_count:0, assigned_total_count:0, items:[], error_message:$m}'
}

command -v jq >/dev/null 2>&1 || { error_payload "jq is required"; exit 0; }
command -v curl >/dev/null 2>&1 || { error_payload "curl is required"; exit 0; }

if ! "$VALIDATOR" "$CONFIG_PATH" >/dev/null 2>&1; then
  error_payload "Invalid config: $CONFIG_PATH"
  exit 0
fi

gitlab_base_url="$(jq -r '.gitlab_base_url // "https://gitlab.com"' "$CONFIG_PATH")"
private_token="$(jq -r '.private_token' "$CONFIG_PATH")"
in_progress_label="$(jq -r '.in_progress_label // "in progress"' "$CONFIG_PATH")"
max_items="$(jq -r '.max_items // 8' "$CONFIG_PATH")"
enable_work_hours_gate="$(jq -r 'if has("enable_work_hours_gate") then .enable_work_hours_gate else true end' "$CONFIG_PATH")"

workday_start="$(jq -r '.workday_start // "10:00"' "$CONFIG_PATH")"
workday_end="$(jq -r '.workday_end // "19:00"' "$CONFIG_PATH")"
workdays_csv="$(jq -r '(.workdays // [1,2,3,4,5]) | join(",")' "$CONFIG_PATH")"

current_day="$(date +%u)"
current_hm="$(date +%H:%M)"

in_workday="false"
if [[ ",${workdays_csv}," == *",${current_day},"* ]]; then
  in_workday="true"
fi

if [[ "$enable_work_hours_gate" == "true" ]] && [[ "$in_workday" != "true" || "$current_hm" < "$workday_start" || "$current_hm" > "$workday_end" ]]; then
  jq -nc '{state:"outside_work_hours", in_progress_count:0, assigned_total_count:0, items:[]}'
  exit 0
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

pages_file="$tmp_dir/pages.txt"
: > "$pages_file"

page=1
while :; do
  response_headers="$tmp_dir/headers_${page}.txt"
  response_body="$tmp_dir/body_${page}.json"

  code="$(curl -sS -L -D "$response_headers" -o "$response_body" -w "%{http_code}" \
    --header "PRIVATE-TOKEN: ${private_token}" \
    --get "${gitlab_base_url}/api/v4/issues" \
    --data-urlencode "scope=assigned_to_me" \
    --data-urlencode "state=opened" \
    --data-urlencode "with_labels_details=true" \
    --data-urlencode "per_page=100" \
    --data-urlencode "page=${page}")" || true

  if [[ "$code" != "200" ]]; then
    if [[ "$code" == "401" ]]; then
      error_payload "GitLab authentication failed (401). Check private_token."
    elif [[ "$code" == "429" ]]; then
      error_payload "GitLab rate limit reached (429)."
    elif [[ -z "$code" || "$code" == "000" ]]; then
      error_payload "Network error while reaching GitLab API."
    else
      error_payload "GitLab API error (${code})."
    fi
    exit 0
  fi

  if ! jq -e 'type == "array"' "$response_body" >/dev/null 2>&1; then
    error_payload "Unexpected GitLab response format."
    exit 0
  fi

  cat "$response_body" >> "$pages_file"

  next_page="$(awk 'BEGIN{IGNORECASE=1} /^x-next-page:/{gsub("\r","",$2); print $2}' "$response_headers" | tail -n1)"
  if [[ -z "$next_page" ]]; then
    break
  fi

  page="$next_page"
done

payload="$(jq -sc \
  --arg label_lc "$(printf '%s' "$in_progress_label" | tr '[:upper:]' '[:lower:]')" \
  --argjson max_items "$max_items" '
  def label_colors:
    (.labels // []) | map(
      if type == "object" then
        (.color // "#8B8B8B")
      else
        "#8B8B8B"
      end
    );
  def label_names:
    (.labels // []) | map(
      if type == "object" then
        (.name // "")
      else
        (tostring)
      end
    ) | map(select(length > 0));
  def has_in_progress($label):
    ((.labels // [])
      | map(
          if type == "object" then (.name // "")
          else tostring
          end
          | ascii_downcase
        )
      | index($label)) != null;

  (add // []) as $all |
  ($all | map(select(has_in_progress($label_lc)))) as $in_progress |
  {
    state: "ok",
    in_progress_count: ($in_progress | length),
    assigned_total_count: ($all | length),
    items: (
      $in_progress
      | .[:$max_items]
      | map({
          title: (.title // ""),
          web_url: (.web_url // ""),
          project: (
            (
              .references.full //
              ((.references.relative // "") | tostring)
            ) | split("#")[0]
          ),
          iid: (.iid // 0),
          labels: label_colors,
          label_names: label_names
      })
    ),
    assigned_items: (
      $all
      | map({
          title: (.title // ""),
          web_url: (.web_url // ""),
          project: (
            (
              .references.full //
              ((.references.relative // "") | tostring)
            ) | split("#")[0]
          ),
          iid: (.iid // 0),
          labels: label_colors,
          label_names: label_names
      })
    )
  }
' "$pages_file")"

if [[ -z "$payload" ]]; then
  error_payload "Failed to build payload."
  exit 0
fi

printf '%s\n' "$payload"
