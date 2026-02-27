#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
TOP_N_ARG="${2:-}"

VALIDATOR="${SCRIPT_DIR}/validate_config.sh"
OUT_DIR="${BASE_DIR}/sources/suggestions"
CONTEXT_DIR="${OUT_DIR}/context"

fail() {
  echo "collect_suggestions_context: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v curl >/dev/null 2>&1 || fail "curl is required"

"$VALIDATOR" "$CONFIG_PATH" >/dev/null 2>&1 || fail "invalid config: $CONFIG_PATH"

gitlab_base_url="$(jq -r '.gitlab_base_url // "https://gitlab.com"' "$CONFIG_PATH")"
private_token="$(jq -r '.private_token' "$CONFIG_PATH")"
default_top_n="$(jq -r '.suggestions.default_top_n // 5' "$CONFIG_PATH")"
in_progress_label="$(jq -r '.in_progress_label // "in progress"' "$CONFIG_PATH")"
repo_aliases_json="$(jq '.standup.repo_aliases // {}' "$CONFIG_PATH")"
user_aliases_json="$(jq '.standup.user_aliases // {}' "$CONFIG_PATH")"
max_candidates_for_llm="$(jq -r '.suggestions.max_candidates_for_llm // 20' "$CONFIG_PATH")"
label_weights_file="${BASE_DIR}/config/suggestions_label_weights.local.json"
[[ "$max_candidates_for_llm" =~ ^[0-9]+$ ]] || fail "suggestions.max_candidates_for_llm must be integer"
(( max_candidates_for_llm >= 1 && max_candidates_for_llm <= 100 )) || fail "suggestions.max_candidates_for_llm must be in [1..100]"

label_coeffs_json='{}'
label_weights_raw_json='{}'
label_weights_source="fallback_builtin"

if [[ -z "$TOP_N_ARG" ]]; then
  TOP_N="$default_top_n"
else
  TOP_N="$TOP_N_ARG"
fi

if [[ "$TOP_N" != "all" && "$TOP_N" != "*" ]]; then
  [[ "$TOP_N" =~ ^[0-9]+$ ]] || fail "TOP_N must be integer or 'all'"
  (( TOP_N >= 1 && TOP_N <= 100 )) || fail "TOP_N must be in [1..100] or 'all'"
fi

now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
ts="$(date +"%Y-%m-%d_%H-%M-%S")"

mkdir -p "$CONTEXT_DIR"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

warnings_file="${tmp_dir}/warnings.jsonl"
: > "$warnings_file"

warn() {
  local message="$1"
  jq -nc --arg msg "$message" '{message:$msg}' >> "$warnings_file"
}

if [[ -f "$label_weights_file" ]]; then
  if jq empty "$label_weights_file" >/dev/null 2>&1; then
    label_weights_raw_json="$(jq '.' "$label_weights_file")"
    label_coeffs_json="$(jq '
      if (.by_key? | type == "object") then
        (.by_key | with_entries(
          .value = (
            if (.value | type) == "object" then (.value.coefficient // 0)
            elif (.value | type) == "number" then .
            else 0 end
          )
        ))
      else {} end
    ' "$label_weights_file")"
    label_weights_source="file:${label_weights_file}"
  else
    warn "label weights file is invalid JSON: ${label_weights_file}"
  fi
else
  warn "label weights file not found, fallback to built-in label rules: ${label_weights_file}"
fi

api_paginated_soft() {
  local path="$1"
  shift
  local pages_file="${tmp_dir}/pages_soft_$(date +%s%N)_$RANDOM.jsonl"
  : > "$pages_file"
  local page=1
  while :; do
    local headers="${tmp_dir}/headers_soft_$(date +%s%N)_$RANDOM.txt"
    local body="${tmp_dir}/body_soft_$(date +%s%N)_$RANDOM.json"
    local code
    code="$(curl -sS -L -D "$headers" -o "$body" -w "%{http_code}" \
      --header "PRIVATE-TOKEN: ${private_token}" \
      --get "${gitlab_base_url}/api/v4${path}" \
      --data-urlencode "per_page=100" \
      --data-urlencode "page=${page}" \
      "$@")" || true
    if [[ "$code" != "200" ]]; then
      warn "${path} returned HTTP ${code}"
      jq -nc '[]'
      return 0
    fi
    if ! jq -e 'type == "array"' "$body" >/dev/null 2>&1; then
      warn "${path} returned non-array JSON"
      jq -nc '[]'
      return 0
    fi
    cat "$body" >> "$pages_file"
    local next_page
    next_page="$(awk 'BEGIN{IGNORECASE=1} /^x-next-page:/{gsub("\r","",$2); print $2}' "$headers" | tail -n1)"
    [[ -n "$next_page" ]] || break
    page="$next_page"
  done
  jq -sc 'add // []' "$pages_file"
}

api_get_object_soft() {
  local path="$1"
  local body="${tmp_dir}/obj_soft_$(date +%s%N)_$RANDOM.json"
  local code
  code="$(curl -sS -L -o "$body" -w "%{http_code}" \
    --header "PRIVATE-TOKEN: ${private_token}" \
    "${gitlab_base_url}/api/v4${path}")" || true
  if [[ "$code" != "200" ]]; then
    warn "GitLab API ${path} returned HTTP ${code}"
    jq -nc '{}'
    return 0
  fi
  cat "$body"
}

api_find_user_by_username() {
  local username="$1"
  local body="${tmp_dir}/user_find_$(date +%s%N)_$RANDOM.json"
  local code
  code="$(curl -sS -L -o "$body" -w "%{http_code}" \
    --header "PRIVATE-TOKEN: ${private_token}" \
    --get "${gitlab_base_url}/api/v4/users" \
    --data-urlencode "username=${username}")" || true
  if [[ "$code" != "200" ]]; then
    warn "/users lookup failed for ${username}: HTTP ${code}"
    jq -nc --arg u "$username" '{username:$u,name:$u,id:null}'
    return 0
  fi
  jq -c --arg u "$username" '
    ((.[0] // {}) | {
      username: ($u),
      id: (.id // null),
      name: ((.name // $u) | tostring)
    })
  ' "$body"
}

actor_json="$(api_get_object_soft "/user")"
actor_context_json="$(printf '%s\n' "$actor_json" | jq '{id, username, name}')"
actor_username="$(printf '%s\n' "$actor_json" | jq -r '.username // ""')"

assigned_open_json="$(api_paginated_soft "/issues" \
  --data-urlencode "scope=assigned_to_me" \
  --data-urlencode "state=opened" \
  --data-urlencode "order_by=updated_at" \
  --data-urlencode "sort=desc")"

selected_issues_json="$(printf '%s\n' "$assigned_open_json" | jq \
  --arg top_n "$TOP_N" \
  --arg in_progress_label_lc "$(printf '%s' "$in_progress_label" | tr '[:upper:]' '[:lower:]')" '
  def norm_labels:
    (.labels // [])
    | map(
        if type == "string" then (ascii_downcase)
        else ((.name // "") | tostring | ascii_downcase)
        end
      );
  def is_in_progress($label):
    ((norm_labels | index($label)) != null);
  if ($top_n == "all" or $top_n == "*") then .
  else
    (
      .[:($top_n | tonumber)]
      + (map(select(is_in_progress($in_progress_label_lc))))
    )
    | unique_by(.id)
  end
')"

selected_count="$(printf '%s\n' "$selected_issues_json" | jq 'length')"
total_open_count="$(printf '%s\n' "$assigned_open_json" | jq 'length')"

issues_enriched_file="${tmp_dir}/suggestions_issues_enriched.jsonl"
: > "$issues_enriched_file"

printf '%s\n' "$selected_issues_json" | jq -c '.[]' | while IFS= read -r issue; do
  project_id="$(printf '%s' "$issue" | jq -r '.project_id')"
  iid="$(printf '%s' "$issue" | jq -r '.iid')"

  notes="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/notes")"
  label_events="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/resource_label_events")"
  state_events="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/resource_state_events")"
  milestone_events="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/resource_milestone_events")"

  jq -nc \
    --argjson issue "$issue" \
    --argjson notes "$notes" \
    --argjson label_events "$label_events" \
    --argjson state_events "$state_events" \
    --argjson milestone_events "$milestone_events" \
    --argjson repo_aliases "$repo_aliases_json" \
    '
      def project_path_from_issue:
        if ($issue.references.full // "") != "" then (($issue.references.full // "") | split("#")[0])
        elif ($issue.web_url // "") != "" then (($issue.web_url | sub("^https?://[^/]+/"; "") | split("/-/issues/")[0]))
        else "unknown/unknown" end;
      def repo_name_from_path($path):
        (($path // "") | split("/") | last // "");
      def map_repo_alias($path):
        (repo_name_from_path($path)) as $rn
        | ($repo_aliases[$rn] // $rn // "unknown");
      def norm_label_names($labels):
        ($labels // [])
        | map(if type == "string" then . else (.name // empty) end)
        | map(select(type == "string" and length > 0))
        | unique;
      (project_path_from_issue) as $project_path
      | {
        issue: {
          id: ($issue.id // null),
          iid: ($issue.iid // null),
          project_id: ($issue.project_id // null),
          project_path: $project_path,
          repo: map_repo_alias($project_path),
          web_url: ($issue.web_url // ""),
          title: ($issue.title // ""),
          description: ($issue.description // ""),
          state: ($issue.state // ""),
          due_date: ($issue.due_date // null),
          labels: norm_label_names($issue.labels),
          author: (
            $issue.author
            | if type == "object" then {id, username, name} else null end
          ),
          assignees: (($issue.assignees // []) | map({id, username, name})),
          created_at: ($issue.created_at // ""),
          updated_at: ($issue.updated_at // "")
        },
        notes: (
          $notes
          | map({
              id,
              created_at,
              updated_at,
              system: (.system // false),
              author: (.author | if type=="object" then {id, username, name} else null end),
              body: (.body // "")
            })
        ),
        system_notes: (
          $notes
          | map(select(.system == true))
          | map({
              id,
              created_at,
              author: (.author | if type=="object" then {id, username, name} else null end),
              body: (.body // "")
            })
        ),
        due_date_events: (
          $notes
          | map(select(.system == true))
          | map(select((.body // "") | test("changed due date to|removed due date"; "i")))
          | map({
              id,
              created_at,
              author: (.author | if type=="object" then {id, username, name} else null end),
              body: (.body // "")
            })
        ),
        resource_label_events: (
          $label_events
          | map({
              id,
              action,
              created_at,
              user: (.user | if type=="object" then {id, username, name} else null end),
              label: (.label | if type=="object" then {id, name} else null end)
            })
        ),
        resource_state_events: (
          $state_events
          | map({
              id,
              state,
              created_at,
              user: (.user | if type=="object" then {id, username, name} else null end)
            })
        ),
        resource_milestone_events: (
          $milestone_events
          | map({
              id,
              action,
              created_at,
              user: (.user | if type=="object" then {id, username, name} else null end),
              milestone: (.milestone | if type=="object" then {id, title} else null end)
            })
        )
      }
    ' >> "$issues_enriched_file"
done

issues_enriched_json="$(jq -sc '.' "$issues_enriched_file")"

usernames_in_context_json="$(printf '%s\n' "$issues_enriched_json" | jq -r --arg actor "$actor_username" '
  [
    $actor,
    (.[]?.issue.author.username // empty),
    (.[]?.issue.assignees[]?.username // empty),
    (.[]?.notes[]?.author.username // empty),
    (.[]?.resource_label_events[]?.user.username // empty),
    (.[]?.resource_state_events[]?.user.username // empty),
    (.[]?.resource_milestone_events[]?.user.username // empty)
  ]
  | map(select(type == "string" and length > 0))
  | unique
')"

users_file="${tmp_dir}/users.jsonl"
: > "$users_file"
while IFS= read -r username; do
  [[ -n "$username" ]] || continue
  api_find_user_by_username "$username" >> "$users_file"
done < <(printf '%s\n' "$usernames_in_context_json" | jq -r '.[]')

user_directory_json="$(jq -sc \
  --argjson aliases "$user_aliases_json" '
  map({
    username: .username,
    id: (.id // null),
    full_name: .name,
    display_name: ($aliases[.username] // ((.name // .username) | tostring | gsub("^\\s+|\\s+$"; "") | split(" ")[0]))
  })
  | unique_by(.username)
  | sort_by(.username)
' "$users_file")"

scored_candidates_json="$(printf '%s\n' "$issues_enriched_json" | jq \
  --arg now_iso "$now_iso" \
  --arg actor_username "$actor_username" \
  --argjson users "$user_directory_json" \
  --argjson label_coeffs "$label_coeffs_json" '
  def clamp01: if . < 0 then 0 elif . > 1 then 1 else . end;
  def nz: if . == null then "" else tostring end;
  def lower: ascii_downcase;
  def any_test($arr): any($arr[]; test(.; "i"));
  def has_any_words($patterns): (nz | any_test($patterns));
  def display_name($u): (first($users[] | select(.username == $u) | .display_name) // $u);
  def round3: ((. * 1000 | round) / 1000);
  def ts_epoch($s): (($s // "") | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601?) // 0;
  def date_epoch($d):
    (($d // "") as $v
      | if $v == "" then 0 else ((($v + "T00:00:00Z") | fromdateiso8601?) // 0) end);

  map(
    . as $row
    | ($row.issue.title // "") as $title
    | ($row.issue.description // "") as $desc
    | ($row.notes // []) as $notes
    | ($row.system_notes // []) as $system_notes
    | ($row.due_date_events // []) as $due_date_events
    | ($row.resource_label_events // []) as $label_events
    | ($row.resource_state_events // []) as $state_events
    | ($row.resource_milestone_events // []) as $milestone_events
    | ($row.issue.labels // []) as $labels
    | ($row.issue.author.username // "") as $author_u
    | (
        [$title, $desc] + ($notes | map(.body // ""))
        | join("\n")
      ) as $blob
    | ($blob | lower) as $blob_l
    | ($desc | length) as $desc_len
    | ($notes | length) as $notes_count
    | (
        $notes
        | map(select((.system // false) | not))
        | sort_by(.created_at)
        | reverse
        | .[:8]
        | map({
            created_at,
            author_username: (.author.username // ""),
            body: ((.body // "") | gsub("\\s+"; " ") | .[0:240])
          })
      ) as $latest_human_notes
    | (
        $system_notes
        | sort_by(.created_at)
        | reverse
        | .[:5]
        | map({
            created_at,
            author_username: (.author.username // ""),
            body: ((.body // "") | gsub("\\s+"; " ") | .[0:240])
          })
      ) as $latest_system_notes
    | (
        $notes
        | map(select((.system // false) | not))
        | map(select((.author.username // "") != $actor_username and (.author.username // "") != ""))
      ) as $non_system_non_actor_notes
    | ($non_system_non_actor_notes | map(.author.username) | unique) as $active_other_usernames
    | (
        [$system_notes[]?.body | scan("unassigned @[A-Za-z0-9_.-]+")]
        | map(sub("^unassigned @"; ""))
        | map(select(length > 0))
        | unique
      ) as $transfer_from_usernames
    | (
        [$system_notes[]?.body | scan("assigned to @[A-Za-z0-9_.-]+")]
        | map(sub("^assigned to @"; ""))
        | map(select(length > 0))
        | unique
      ) as $transfer_to_usernames
    | (
        ($transfer_to_usernames | index($actor_username)) != null
      ) as $has_transfer_to_me

    | (
        ($labels | map((. // "") | lower)) as $label_keys
        | (
            if ($label_keys | length) == 0 then 0
            else (($label_keys | map($label_coeffs[.] // 0) | add) / ($label_keys | length))
            end
          ) as $label_weight_avg
        | (
            if any($label_keys[]?; test("critical|blocker|high|security|sev1|p1")) then 0.45
            elif any($label_keys[]?; test("major|p2")) then 0.25
            else 0 end
          ) as $label_builtin
        | (($label_builtin + $label_weight_avg) | clamp01)
      ) as $label_impact
    | (if ($blob_l | test("production|\\bprod\\b|outage|security|sql injection|data loss|cannot|не работает|нельзя"; "i")) then 0.25 else 0 end) as $text_impact
    | (if ($blob_l | test("import|payment|auth|declaration|upload|login|checkout"; "i")) then 0.15 else 0 end) as $area_impact
    | (($label_impact + $text_impact + $area_impact) | clamp01) as $impact_score

    | (ts_epoch($row.issue.updated_at)) as $updated_epoch
    | (ts_epoch($now_iso)) as $now_epoch
    | (date_epoch($row.issue.due_date)) as $due_epoch
    | (if $due_epoch > 0 and $now_epoch > 0 then (($due_epoch - $now_epoch) / 86400) else null end) as $days_to_due
    | (if $updated_epoch > 0 and $now_epoch > 0 then (($now_epoch - $updated_epoch) / 3600) else 9999 end) as $age_hours
    | (if $age_hours < 24 then 1
       elif $age_hours < 72 then 0.7
       elif $age_hours < 168 then 0.45
       else 0.25 end) as $fresh_base
    | (
        $notes
        | map(select((.system // false) == true))
        | map(select((ts_epoch(.created_at)) >= ($now_epoch - 21600)))
        | length
      ) as $recent_system_changes
    | (
        $notes
        | map(select((.system // false) | not))
        | map(select((ts_epoch(.created_at)) >= ($now_epoch - 21600)))
        | length
      ) as $recent_non_system_comments
    | (if $recent_system_changes > 0 and $recent_non_system_comments == 0 then 0.2 else 0 end) as $fresh_penalty
    | (($fresh_base - $fresh_penalty) | clamp01) as $freshness_score
    | (
        if $days_to_due == null then 0
        elif $days_to_due <= 0 then 1
        elif $days_to_due <= 1 then 0.9
        elif $days_to_due <= 3 then 0.75
        elif $days_to_due <= 7 then 0.55
        elif $days_to_due <= 14 then 0.35
        else 0.1
        end
      ) as $due_date_urgency_score
    | (
        $due_date_events
        | map(select((ts_epoch(.created_at)) >= ($now_epoch - 604800)))
        | length
      ) as $due_date_changes_7d

    | (if ($author_u | length) > 0 then 0.4 else 0 end) as $own_author
    | (if ($active_other_usernames | length) > 0 then 0.3 else 0 end) as $own_active
    | (if $has_transfer_to_me then 0.2 else 0 end) as $own_transfer
    | (
        [$system_notes[]?.body | select(test("assigned to|unassigned"; "i"))] | length
      ) as $assignee_change_mentions
    | (if $assignee_change_mentions <= 2 then 0.1 else 0 end) as $own_stability
    | (($own_author + $own_active + $own_transfer + $own_stability) | clamp01) as $ownership_clarity

    | (if ($blob_l | test("steps to reproduce|\\brepro\\b|шаг(и|ов)?|воспроизв"; "i")) then 1 else 0 end) as $repro_steps
    | (if ($blob_l | test("expected|actual|ожида|факт"; "i")) then 1 else 0 end) as $repro_exp
    | (if ($blob_l | test("screenshot|video|stacktrace|\\berror\\b|\\bexception\\b|лог|trace"; "i")) then 1 else 0 end) as $repro_artifact
    | (if ($blob_l | test("endpoint|\\bapi\\b|module|component|\\bfile\\b|\\bpage\\b|\\bui\\b|screen"; "i")) then 1 else 0 end) as $repro_tech_anchor
    | (if ($blob_l | test("acceptance|done when|критер|готово когда"; "i")) then 1 else 0 end) as $repro_acceptance
    | ((($repro_steps + $repro_exp + $repro_artifact + $repro_tech_anchor + $repro_acceptance) / 5) | clamp01) as $ready_to_start_score
    | (($ready_to_start_score * 0.8 + (if $repro_steps == 1 and $repro_exp == 1 then 0.2 else 0 end)) | clamp01) as $repro_clarity

    | (if ($blob_l | test("\\bblocked\\b|\\bwaiting\\b|depends on|ожидаем|ждем|после .* будет|blocked by"; "i")) then 0.35 else 0 end) as $dep_blocked
    | (if ($blob_l | test("qa|другая команда|backend team|frontend team|review team"; "i")) then 0.25 else 0 end) as $dep_team
    | (if ($blob_l | test("access|permission|нет доступа|данных нет|need data"; "i")) then 0.2 else 0 end) as $dep_access
    | (if ($blob_l | test("workaround|можно начать|temporary fix|interim"; "i")) then 0.15 else 0 end) as $dep_relief
    | (($dep_blocked + $dep_team + $dep_access - $dep_relief) | clamp01) as $dependency_wait_risk

    | ($now_epoch - 604800) as $window7_epoch
    | (
        (
          ($label_events | map(select((ts_epoch(.created_at)) >= $window7_epoch)) | length)
          +
          ($state_events | map(select((ts_epoch(.created_at)) >= $window7_epoch)) | length)
          +
          ($system_notes | map(select((.body // "") | test("assigned to|unassigned"; "i"))) | map(select((ts_epoch(.created_at)) >= $window7_epoch)) | length)
        )
      ) as $changes7
    | (if (
          (any($label_events[]?; ((.label.name // "") | lower | test("in progress"))) and any($label_events[]?; ((.label.name // "") | lower | test("ready for testing"))))
          or
          (any($label_events[]?; (((.label.name // "") | lower | test("in progress")) and ((.action // "") == "remove"))) and any($label_events[]?; (((.label.name // "") | lower | test("in progress")) and ((.action // "") == "add"))))
        ) then 0.2 else 0 end) as $cycle_bonus
    | (((($changes7 / 8) + $cycle_bonus + (if $due_date_changes_7d >= 3 then 0.15 elif $due_date_changes_7d == 2 then 0.08 else 0 end))) | (if . > 1 then 1 else . end) | clamp01) as $volatility_risk

    | (($desc_len + (($notes | map((.body // "") | length) | add) // 0)) as $ctx_chars |
        if $ctx_chars < 3000 and $notes_count < 8 then 0
        elif $ctx_chars < 9000 and $notes_count < 20 then 0.1
        elif ($blob_l | test("summary|tl;dr|итог|резюме"; "i")) then 0.15
        else 0.25 end
      ) as $context_volume_penalty

    | (
        if $has_transfer_to_me then
          (
            (if ($blob_l | test("done|сделал|сделано|already fixed|готово"; "i")) then 0.5 else 0 end)
            + (if ($blob_l | test("left|осталось|todo|next step|дальше"; "i")) then 0.3 else 0 end)
            + (if ($blob_l | test("risk|риск|watchout|подводный"; "i")) then 0.2 else 0 end)
          )
        else 0 end
      | clamp01) as $handoff_quality

    | (if ($blob_l | test("duplicate|дубликат|same as|already exists"; "i")) then 0.35 else 0 end) as $dup_dup
    | (if $desc_len < 120 and $notes_count == 0 then 0.25 else 0 end) as $dup_short
    | (if ($blob_l | test("on one hand|on the other hand|с одной стороны|с другой стороны|противореч"; "i")) then 0.25 else 0 end) as $dup_contradict
    | (if $repro_steps == 0 and $repro_exp == 0 then 0.15 else 0 end) as $dup_no_repro
    | (($dup_dup + $dup_short + $dup_contradict + $dup_no_repro) | clamp01) as $duplicate_or_unclear_risk

    | (if ($blob_l | test("refactor all|global|across|везде|во всех|массово"; "i")) then 1 else 0 end) as $is_broad
    | (
        (
          (if $is_broad == 0 then 0.2 else 0 end)
          + (if ($blob_l | test("button|field|input|dropdown|page|endpoint|\\bui\\b|\\bapi\\b"; "i")) then 0.2 else 0 end)
          + (if $dependency_wait_risk < 0.4 then 0.2 else 0 end)
          + (if $ready_to_start_score > 0.6 then 0.2 else 0 end)
          + (if any($labels[]?; (. | lower) | test("bug|hotfix|minor|quick")) then 0.2 else 0 end)
        )
        | clamp01
      ) as $quick_win_pattern

    | ((0.35*$impact_score + 0.15*$freshness_score + 0.15*$ownership_clarity + 0.20*$quick_win_pattern + 0.25*$due_date_urgency_score - 0.25*$dependency_wait_risk - 0.20*$volatility_risk - 0.20*$duplicate_or_unclear_risk) | clamp01) as $priority_to_pick_now
    | ((0.40*(1-$ready_to_start_score) + 0.20*$dependency_wait_risk + 0.15*$volatility_risk + 0.15*$context_volume_penalty + 0.10*(1-$handoff_quality)) | clamp01) as $effort_to_enter
    | ((0.65*$priority_to_pick_now + 0.35*(1-$effort_to_enter)) | clamp01) as $score_total

    | (
        (
          (if $desc_len > 0 then 0.2 else 0 end)
          + (if $notes_count > 0 then 0.2 else 0 end)
          + (if (($label_events|length) + ($state_events|length) + ($milestone_events|length)) > 0 then 0.2 else 0 end)
          + (if ($author_u|length) > 0 or ($active_other_usernames|length) > 0 then 0.2 else 0 end)
          + (if $repro_steps == 1 or $repro_exp == 1 or $repro_artifact == 1 then 0.2 else 0 end)
          - (if $duplicate_or_unclear_risk > 0.6 then 0.15 else 0 end)
          - (if $context_volume_penalty > 0.24 and ($blob_l | test("summary|tl;dr|итог|резюме"; "i") | not) then 0.1 else 0 end)
        )
        | clamp01
      ) as $confidence

    | (
        [
          (if ($author_u | length) > 0 then {username: $author_u, reason: "author"} else empty end),
          (
            if ($active_other_usernames | length) > 0 then
              ($active_other_usernames[-1] // "") as $u
              | if $u != "" then {username: $u, reason: "recent_active_commenter"} else empty end
            else empty end
          ),
          ($transfer_from_usernames[]? | select(. != "") | {username: ., reason: "previous_assignee_or_transfer_from"})
        ]
        | map(. + {name: display_name(.username)})
        | unique_by(.username)
      ) as $who_to_ping_candidates
    | (
        [
          (if $impact_score >= 0.55 then "high_impact" else empty end),
          (if $due_date_urgency_score >= 0.75 then "due_date_urgent" else empty end),
          (if $quick_win_pattern >= 0.6 then "quick_win_shape" else empty end),
          (if $repro_clarity >= 0.6 then "good_repro_context" else empty end),
          (if $ownership_clarity >= 0.6 then "clear_owner_contact" else empty end),
          (if $freshness_score >= 0.7 then "fresh_activity" else empty end)
        ]
      ) as $score_reasons_positive
    | (
        [
          (if $dependency_wait_risk >= 0.45 then "has_dependencies_or_waiting" else empty end),
          (if $due_date_changes_7d >= 2 then "due_date_changed_often" else empty end),
          (if $duplicate_or_unclear_risk >= 0.35 then "unclear_or_duplicate_risk" else empty end),
          (if $context_volume_penalty >= 0.2 then "large_context_to_read" else empty end),
          (if $volatility_risk >= 0.4 then "high_direction_volatility" else empty end),
          (if $ready_to_start_score <= 0.3 then "weak_starting_context" else empty end)
        ]
      ) as $score_reasons_negative
    | (
        [
          (if $ready_to_start_score <= 0.3 then "No clear first step from issue context." else empty end),
          (if $dependency_wait_risk >= 0.45 then "Potential external dependency/blocker." else empty end),
          (if $due_date_changes_7d >= 2 then "Due date changed multiple times recently." else empty end),
          (if $duplicate_or_unclear_risk >= 0.45 then "Risk of unclear or duplicate issue statement." else empty end),
          (if ($who_to_ping_candidates | length) == 0 then "No obvious owner/contact detected." else empty end)
        ]
      ) as $watchouts

    | {
        issue: {
          iid: $row.issue.iid,
          ref: ("#" + (($row.issue.iid // 0) | tostring)),
          project_path: $row.issue.project_path,
          repo: $row.issue.repo,
          title: $row.issue.title,
          web_url: $row.issue.web_url,
          updated_at: $row.issue.updated_at,
          labels: $row.issue.labels
        },
        score_axes: {
          priority_to_pick_now: ($priority_to_pick_now | round3),
          effort_to_enter: ($effort_to_enter | round3)
        },
        score_total: ($score_total | round3),
        confidence: ($confidence | round3),
        repro_checklist: {
          has_steps: ($repro_steps == 1),
          has_expected_actual: ($repro_exp == 1),
          has_artifacts: ($repro_artifact == 1),
          has_tech_anchor: ($repro_tech_anchor == 1),
          has_acceptance: ($repro_acceptance == 1)
        },
        signals: {
          impact_score: ($impact_score | round3),
          freshness_score: ($freshness_score | round3),
          ownership_clarity: ($ownership_clarity | round3),
          ready_to_start_score: ($ready_to_start_score | round3),
          repro_clarity: ($repro_clarity | round3),
          due_date_urgency_score: ($due_date_urgency_score | round3),
          dependency_wait_risk: ($dependency_wait_risk | round3),
          volatility_risk: ($volatility_risk | round3),
          context_volume_penalty: ($context_volume_penalty | round3),
          handoff_quality: ($handoff_quality | round3),
          duplicate_or_unclear_risk: ($duplicate_or_unclear_risk | round3),
          quick_win_pattern: ($quick_win_pattern | round3)
        },
        score_reasons_positive: $score_reasons_positive,
        score_reasons_negative: $score_reasons_negative,
        watchouts: $watchouts,
        who_to_ping_candidates: $who_to_ping_candidates,
        latest_human_notes: $latest_human_notes,
        latest_system_notes: $latest_system_notes,
        derivation_debug: {
          updated_age_hours: ($age_hours | round3),
          due_date: ($row.issue.due_date // null),
          days_to_due: (if $days_to_due == null then null else ($days_to_due | round3) end),
          due_date_changes_7d: $due_date_changes_7d,
          notes_count: $notes_count,
          recent_system_changes: $recent_system_changes,
          recent_non_system_comments: $recent_non_system_comments,
          changes_in_7d: $changes7,
          has_transfer_to_me: $has_transfer_to_me,
          transfer_from_usernames: $transfer_from_usernames,
          transfer_to_usernames: $transfer_to_usernames
        }
      }
  )
  | sort_by(-.score_total, -.score_axes.priority_to_pick_now, .score_axes.effort_to_enter, .issue.iid)
')"

llm_input_candidates_json="$(printf '%s\n' "$scored_candidates_json" | jq --argjson k "$max_candidates_for_llm" '.[0:$k]')"

issue_catalog_json="$(printf '%s\n' "$scored_candidates_json" | jq '
  map({
    ref: .issue.ref,
    repo: (.issue.repo // "unknown"),
    title: (.issue.title // ""),
    web_url: (.issue.web_url // "")
  })
  | unique_by(.ref)
')"

dataset_summary_json="$(printf '%s\n' "$scored_candidates_json" | jq '
  {
    candidates_total: length,
    with_high_impact: (map(select(.signals.impact_score >= 0.55)) | length),
    with_dependency_risk: (map(select(.signals.dependency_wait_risk >= 0.45)) | length),
    with_weak_repro: (map(select(.repro_checklist.has_steps == false and .repro_checklist.has_expected_actual == false)) | length),
    with_quick_win_shape: (map(select(.signals.quick_win_pattern >= 0.6)) | length),
    with_low_confidence: (map(select(.confidence < 0.5)) | length)
  }
')"

global_watchouts_json="$(printf '%s\n' "$llm_input_candidates_json" | jq '
  [
    .[] as $c
    | ($c.watchouts // [])[]
    | select(length > 0)
    | "\($c.issue.project_path)\($c.issue.ref): \(.)"
  ]
  | unique
')"

scoring_weights_json='{
  "priority_to_pick_now": {
    "impact_score": 0.35,
    "freshness_score": 0.15,
    "ownership_clarity": 0.15,
    "quick_win_pattern": 0.20,
    "due_date_urgency_score": 0.25,
    "dependency_wait_risk": -0.25,
    "volatility_risk": -0.20,
    "duplicate_or_unclear_risk": -0.20
  },
  "effort_to_enter": {
    "not_ready_to_start_score": 0.40,
    "dependency_wait_risk": 0.20,
    "volatility_risk": 0.15,
    "context_volume_penalty": 0.15,
    "not_handoff_quality": 0.10
  },
  "score_total": {
    "priority_to_pick_now": 0.65,
    "inverse_effort_to_enter": 0.35
  }
}'

warnings_json="$(jq -sc 'map(.message)' "$warnings_file")"

context_md_file="${CONTEXT_DIR}/context_${ts}.md"

{
  echo "# Suggestions Context (Raw)"
  echo
  echo "Generated (UTC): ${now_iso}"
  echo "Task selection mode: assigned_to_me + state=opened + top_n + always_include_label='${in_progress_label}'"
  echo "TOP_N requested: ${TOP_N}"
  echo "Total opened assigned issues: ${total_open_count}"
  echo "Selected issues for suggestions: ${selected_count}"
  echo "max_candidates_for_llm (config): ${max_candidates_for_llm}"
  echo "label_weights_source: ${label_weights_source}"
  echo
  echo "## Actor Raw"
  echo
  echo '```json'
  printf '%s\n' "$actor_context_json" | jq '.'
  echo '```'
  echo
  echo "## User Directory Raw"
  echo
  echo '```json'
  printf '%s\n' "$user_directory_json" | jq '.'
  echo '```'
  echo
  echo "## Repo Aliases Raw"
  echo
  echo '```json'
  printf '%s\n' "$repo_aliases_json" | jq '.'
  echo '```'
  echo
  echo "## Scoring Weights Raw"
  echo
  echo '```json'
  printf '%s\n' "$scoring_weights_json" | jq '.'
  echo '```'
  echo
  echo "## Label Weights Raw"
  echo
  echo '```json'
  jq -n \
    --arg source "$label_weights_source" \
    --arg path "$label_weights_file" \
    --argjson coeffs "$label_coeffs_json" \
    --argjson raw "$label_weights_raw_json" \
    '{
      source: $source,
      path: $path,
      coefficients_by_key: $coeffs,
      raw_file: $raw
    }'
  echo '```'
  echo
  echo "## Top Candidates Raw (For Suggestions LLM)"
  echo
  echo '```json'
  printf '%s\n' "$llm_input_candidates_json" | jq '.'
  echo '```'
  echo
  echo "## Issue Catalog Raw"
  echo
  echo '```json'
  printf '%s\n' "$issue_catalog_json" | jq '.'
  echo '```'
  echo
  echo "## Dataset Summary Raw"
  echo
  echo '```json'
  printf '%s\n' "$dataset_summary_json" | jq '.'
  echo '```'
  echo
  echo "## Global Watchouts Raw"
  echo
  echo '```json'
  printf '%s\n' "$global_watchouts_json" | jq '.'
  echo '```'
  echo
  echo "## Warnings Raw"
  echo
  echo '```json'
  printf '%s\n' "$warnings_json" | jq '.'
  echo '```'
} > "$context_md_file"

echo "context_md=${context_md_file}"
echo "selected_count=${selected_count}"
echo "total_open_count=${total_open_count}"
echo "top_n=${TOP_N}"
