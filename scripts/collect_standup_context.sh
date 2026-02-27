#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
LOOKBACK_HOURS="${2:-24}"
VALIDATOR="${SCRIPT_DIR}/validate_config.sh"
FETCH_PANEL="${SCRIPT_DIR}/fetch_gitlab_data.sh"
OUT_DIR="${BASE_DIR}/standup-local"
CONTEXT_DIR="${OUT_DIR}/context"
REPLIES_DIR="${OUT_DIR}/replies"

fail() {
  echo "collect_standup_context: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v curl >/dev/null 2>&1 || fail "curl is required"

[[ "$LOOKBACK_HOURS" =~ ^[0-9]+$ ]] || fail "LOOKBACK_HOURS must be integer"
(( LOOKBACK_HOURS >= 1 && LOOKBACK_HOURS <= 720 )) || fail "LOOKBACK_HOURS must be in [1..720]"

"$VALIDATOR" "$CONFIG_PATH" >/dev/null 2>&1 || fail "invalid config: $CONFIG_PATH"

gitlab_base_url="$(jq -r '.gitlab_base_url // "https://gitlab.com"' "$CONFIG_PATH")"
private_token="$(jq -r '.private_token' "$CONFIG_PATH")"
qa_username="$(jq -r '.qa_handoff.assignee_username // .team.qa_username // "qa-user"' "$CONFIG_PATH")"
qa_target_label="$(jq -r '.qa_handoff.target_label // "Ready for Testing"' "$CONFIG_PATH")"
in_progress_label="$(jq -r '.in_progress_label // "in progress"' "$CONFIG_PATH")"

now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
if since_iso="$(date -u -v-"${LOOKBACK_HOURS}"H +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null)"; then
  :
elif command -v gdate >/dev/null 2>&1; then
  since_iso="$(gdate -u -d "${LOOKBACK_HOURS} hours ago" +"%Y-%m-%dT%H:%M:%SZ")"
else
  fail "cannot compute since time (need macOS date -v or gdate)"
fi

since_day="$(printf '%s' "$since_iso" | cut -d'T' -f1)"
ts="$(date +"%Y-%m-%d_%H-%M-%S")"
DAYS_COUNT=$(( (LOOKBACK_HOURS + 23) / 24 ))

mkdir -p "$CONTEXT_DIR" "$REPLIES_DIR"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

warnings_file="${tmp_dir}/warnings.jsonl"
: > "$warnings_file"
commits_file="${tmp_dir}/commits.jsonl"
: > "$commits_file"

warn() {
  local message="$1"
  jq -nc --arg msg "$message" '{message:$msg}' >> "$warnings_file"
}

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

api_get_object() {
  local path="$1"
  local body="${tmp_dir}/obj_$(date +%s%N)_$RANDOM.json"
  local code
  code="$(curl -sS -L -o "$body" -w "%{http_code}" \
    --header "PRIVATE-TOKEN: ${private_token}" \
    "${gitlab_base_url}/api/v4${path}")" || true
  if [[ "$code" != "200" ]]; then
    fail "GitLab API ${path} failed with HTTP ${code}"
  fi
  cat "$body"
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
    jq -nc --arg u "$username" '{username:$u,name:$u}'
    return 0
  fi
  jq -c --arg u "$username" '
    ((.[0] // {}) | {
      username: ($u),
      name: ((.name // $u) | tostring)
    })
  ' "$body"
}

panel_payload="$("$FETCH_PANEL" "$CONFIG_PATH")"
panel_payload_context="$(printf '%s\n' "$panel_payload" | jq '
  {
    state,
    in_progress_count,
    assigned_total_count
  }
')"
me_json="$(api_get_object "/user")"
actor_context_json="$(printf '%s\n' "$me_json" | jq '{id, username}')"
actor_username="$(printf '%s\n' "$me_json" | jq -r '.username // ""')"
actor_name="$(printf '%s\n' "$me_json" | jq -r '.name // ""')"
actor_email="$(printf '%s\n' "$me_json" | jq -r '.email // ""')"
actor_commit_email="$(printf '%s\n' "$me_json" | jq -r '.commit_email // ""')"
actor_nick="$(printf '%s' "$actor_username" | cut -d'-' -f1)"
commit_author_emails_json="$(jq -n \
  --argjson cfg "$(jq '.standup.commit_author_emails // []' "$CONFIG_PATH")" \
  --arg e1 "$actor_email" \
  --arg e2 "$actor_commit_email" \
  '$cfg + [$e1, $e2] | map(select(type == "string" and length > 0)) | unique'
)"
commit_author_email_contains_json="$(jq -n \
  --argjson cfg "$(jq '.standup.commit_author_email_contains // []' "$CONFIG_PATH")" \
  --arg nick "$actor_nick" \
  '$cfg + [$nick] | map(select(type == "string" and length > 0) | ascii_downcase) | unique'
)"
identity_mapping_json="$(jq -n \
  --arg actor_name "$actor_name" \
  --arg actor_username "$actor_username" \
  --argjson emails "$commit_author_emails_json" \
  --argjson email_contains "$commit_author_email_contains_json" \
  '{
    actor: {
      name: $actor_name,
      username: $actor_username
    },
    treat_as_same_person_when: {
      commit_author_email_exact_in: $emails,
      commit_author_email_contains_any: $email_contains
    },
    note: "All commit authors matching these rules are treated as the same person (actor)."
  }'
)"
user_aliases_json="$(jq '.standup.user_aliases // {}' "$CONFIG_PATH")"
repo_aliases_json="$(jq '.standup.repo_aliases // {}' "$CONFIG_PATH")"
updated_issues_json="$(api_paginated_soft "/issues" \
  --data-urlencode "scope=assigned_to_me" \
  --data-urlencode "state=all" \
  --data-urlencode "updated_after=${since_iso}")"
actor_events_json="$(api_paginated_soft "/events" \
  --data-urlencode "after=${since_iso}")"

seed_refs_json="$(jq -n \
  --argjson updated "$updated_issues_json" \
  --argjson events "$actor_events_json" '
  (
    ($updated | map({
      project_id: .project_id,
      iid: .iid
    }))
    +
    (
      $events
      | map(select((.project_id != null) and (.target_iid != null)))
      | map({
          project_id: .project_id,
          iid: .target_iid
        })
    )
  )
  | map(select(.project_id != null and .iid != null))
  | unique_by(.project_id, .iid)
')"

issues_enriched_file="${tmp_dir}/issues_enriched.jsonl"
: > "$issues_enriched_file"

printf '%s' "$seed_refs_json" | jq -c '.[]' | while IFS= read -r ref; do
  project_id="$(printf '%s' "$ref" | jq -r '.project_id')"
  iid="$(printf '%s' "$ref" | jq -r '.iid')"

  issue="$(printf '%s' "$updated_issues_json" | jq -c \
    --argjson pid "$project_id" \
    --argjson iid "$iid" \
    'first(.[] | select((.project_id == $pid) and (.iid == $iid))) // empty'
  )"
  if [[ -z "$issue" ]]; then
    issue="$(api_get_object_soft "/projects/${project_id}/issues/${iid}")"
  fi
  if [[ -z "$issue" ]] || [[ "$(printf '%s' "$issue" | jq -r 'type')" != "object" ]]; then
    continue
  fi
  if [[ "$(printf '%s' "$issue" | jq -r '.id // empty')" == "" ]]; then
    continue
  fi

  notes="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/notes")"
  label_events="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/resource_label_events")"
  state_events="$(api_paginated_soft "/projects/${project_id}/issues/${iid}/resource_state_events")"

  jq -nc \
    --argjson issue "$issue" \
    --arg since "$since_iso" \
    --arg actor_username "$actor_username" \
    --arg actor_name "$actor_name" \
    --arg qa_target_label "$qa_target_label" \
    --arg in_progress_label "$in_progress_label" \
    --argjson notes "$notes" \
    --argjson label_events "$label_events" \
    --argjson state_events "$state_events" \
    '
      def in_window:
        ((.created_at // .updated_at // "") >= $since);
      def is_actor:
        ((.author.username // .user.username // "") == $actor_username);
      def not_actor:
        ((.author.username // .user.username // "") != $actor_username);
      def short_text($s; $max):
        (($s // "") | gsub("\\s+"; " ")) as $t
        | if ($t | length) > $max then ($t[0:$max] + "...") else $t end;
      def mentions_actor:
        (((.body // "") | ascii_downcase) | contains($actor_username | ascii_downcase))
        or (((.body // "") | ascii_downcase) | contains($actor_name | ascii_downcase));
      def is_key_label:
        ((.label.name // "" | ascii_downcase) == ($qa_target_label | ascii_downcase))
        or ((.label.name // "" | ascii_downcase) == ($in_progress_label | ascii_downcase));
      def extract_users($re; $prefix):
        [((.body // "") | scan($re)) | sub($prefix; "")];
      {
        issue: (
          {
            iid: ($issue.iid // null),
            project_path: (($issue.web_url // "") | sub("^https?://[^/]+/"; "") | split("/-/issues/")[0]),
            web_url: ($issue.web_url // ""),
            title: ($issue.title // ""),
            description: short_text($issue.description; 600),
            state: ($issue.state // ""),
            labels: ($issue.labels // []),
            assignees: (($issue.assignees // []) | map({username})),
            updated_at: ($issue.updated_at // "")
          }
        ),
        notes_in_window: (
          $notes
          | map(select(in_window))
          | map(select((.system // false) | not))
          | map(select(is_actor))
          | map({
              created_at,
              body: short_text(.body; 320)
            })
        ),
        assignee_events_in_window: (
          $notes
          | map(select(in_window))
          | map(select(.system == true))
          | map(select(is_actor))
          | map(select((.body // "") | test("assigned to|unassigned"; "i")))
          | map({
              created_at,
              body: short_text(.body; 220)
            })
        ),
        external_events_in_window: (
          (
            $label_events
            | map(select(in_window))
            | map(select(not_actor))
            | map(select(is_key_label))
            | map({
                type: "label",
                created_at,
                by_username: (.user.username // ""),
                action,
                label: (.label.name // "")
              })
          )
          +
          (
            $notes
            | map(select(in_window))
            | map(select(.system == true))
            | map(select(not_actor))
            | map(select(mentions_actor))
            | map(select((.body // "") | test("assigned to|unassigned|assignee"; "i")))
            | map({
                type: "assignee",
                created_at,
                by_username: (.author.username // ""),
                details: short_text(.body; 220),
                assigned_to_usernames: extract_users("assigned to @[A-Za-z0-9_.-]+"; "^assigned to @"),
                unassigned_usernames: extract_users("unassigned @[A-Za-z0-9_.-]+"; "^unassigned @")
              })
          )
        ),
        label_events_in_window: (
          $label_events
          | map(select(in_window))
          | map(select(is_actor))
          | map({
              created_at,
              action,
              label: (.label | if type=="object" then {name} else null end)
            })
        ),
        state_events_in_window: (
          $state_events
          | map(select(in_window))
          | map(select(is_actor))
          | map({
              created_at,
              state
            })
        )
      }
    ' >> "$issues_enriched_file"
done

issues_enriched_json="$(jq -sc '.' "$issues_enriched_file")"
usernames_in_context_json="$(printf '%s\n' "$issues_enriched_json" | jq -r \
  --arg actor "$actor_username" \
  --arg qa "$qa_username" '
  [
    $actor,
    $qa,
    (.[]?.issue.assignees[]?.username // empty),
    (.[]?.external_events_in_window[]?.by_username // empty),
    (.[]?.external_events_in_window[]?.assigned_to_usernames[]? // empty),
    (.[]?.external_events_in_window[]?.unassigned_usernames[]? // empty)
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
    full_name: .name,
    first_name: (
      ((.name // .username) | tostring | gsub("^\\s+|\\s+$"; "") | split(" ")[0])
    ),
    display_name: (
      ($aliases[.username] // ((.name // .username) | tostring | gsub("^\\s+|\\s+$"; "") | split(" ")[0]))
    )
  })
  | unique_by(.username)
  | sort_by(.username)
' "$users_file")"
issues_enriched_json="$(printf '%s\n' "$issues_enriched_json" | jq \
  --argjson users "$user_directory_json" '
  def display_name($u):
    (first($users[] | select(.username == $u) | .display_name) // $u);
  map(
    .issue.assignees |= map(
      . + {display_name: display_name(.username)}
    )
    | .external_events_in_window |= map(
      . + {
        by_name: display_name(.by_username),
        assigned_to_names: ((.assigned_to_usernames // []) | map(display_name(.))),
        unassigned_names: ((.unassigned_usernames // []) | map(display_name(.)))
      }
    )
  )
')"
deterministic_warnings_json="$(printf '%s\n' "$issues_enriched_json" | jq -r \
  --arg qa_user "$qa_username" \
  --arg qa_label "$qa_target_label" '
  [
    .[] as $row
    | (($row.issue.assignees // []) | map(.username // "" | ascii_downcase)) as $current_assignees
    | (
        (($row.label_events_in_window // []) + (($row.external_events_in_window // []) | map(select(.type == "label") | {action, label: {name: .label}})))
        | map(select((.action == "add") and ((.label.name // "" | ascii_downcase) == ($qa_label | ascii_downcase))))
        | length
      ) as $qa_add_count
    | select($qa_add_count > 0)
    | select(($current_assignees | index($qa_user | ascii_downcase)) == null)
    | "В issue \($row.issue.project_path)#\($row.issue.iid) добавлен \($qa_label), но assignee не переключен на @\($qa_user)."
  ]
')"
warnings_json="$(jq -sc 'map(.message)' "$warnings_file")"

while IFS= read -r repo_def; do
  [[ -n "$repo_def" ]] || continue
  repo_path="$(printf '%s' "$repo_def" | jq -r '
    if type == "string" then .
    elif type == "object" then (.path // "")
    else ""
    end
  ')"
  repo_name="$(printf '%s' "$repo_def" | jq -r '
    if type == "string" then ""
    elif type == "object" then (.name // "")
    else ""
    end
  ')"
  if [[ -z "$repo_path" ]]; then
    warn "standup.commit_repos entry without path"
    continue
  fi
  if [[ -z "$repo_name" ]]; then
    repo_name="$(basename "$repo_path")"
  fi
  if [[ ! -d "$repo_path" ]]; then
    warn "commit repo path not found: ${repo_path}"
    continue
  fi
  if ! git -C "$repo_path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    warn "not a git repository: ${repo_path}"
    continue
  fi

  raw_commits="$(git -C "$repo_path" log \
    --since="$since_iso" \
    --until="$now_iso" \
    --date=iso-strict \
    --pretty=format:'%H%x1f%aI%x1f%an%x1f%ae%x1f%s%x1f%b%x1e' || true)"

  while IFS= read -r -d $'\x1e' commit_row; do
    [[ -n "$commit_row" ]] || continue
    IFS=$'\x1f' read -r sha authored_at author_name author_email subject body <<< "$commit_row"
    [[ -n "${sha:-}" ]] || continue
    read -r lines_added lines_deleted < <(
      git -C "$repo_path" show --numstat --format= "$sha" 2>/dev/null | awk '
        BEGIN{a=0;d=0}
        {
          if ($1 ~ /^[0-9]+$/) a += $1;
          if ($2 ~ /^[0-9]+$/) d += $2;
        }
        END { print a, d }
      '
    )
    jq -nc \
      --arg repo_name "$repo_name" \
      --arg sha "$sha" \
      --arg authored_at "${authored_at:-}" \
      --arg author_name "${author_name:-}" \
      --arg author_email "${author_email:-}" \
      --arg subject "${subject:-}" \
      --arg body "${body:-}" \
      --argjson lines_added "${lines_added:-0}" \
      --argjson lines_deleted "${lines_deleted:-0}" '
      {
        repo: {
          name: $repo_name
        },
        sha: $sha,
        authored_at: $authored_at,
        author_name: $author_name,
        author_email: $author_email,
        author_username: ($author_email | split("@")[0]),
        subject: $subject,
        body: $body,
        lines_added: $lines_added,
        lines_deleted: $lines_deleted
      }
    ' >> "$commits_file"
  done < <(printf '%s\x1e' "$raw_commits")
done < <(jq -c '(.standup.commit_repos // [])[]?' "$CONFIG_PATH")

commits_json="$(jq -sc \
  --argjson emails "$commit_author_emails_json" \
  --argjson email_contains "$commit_author_email_contains_json" \
  --argjson repo_aliases "$repo_aliases_json" \
  --arg actor_name "$actor_name" \
  --arg actor_username "$actor_username" '
  .
  | map(. as $c | select(
      (($emails | index($c.author_email)) != null)
      or (
        ($c.author_email // "") as $ae
        | ($ae | ascii_downcase) as $ae_l
        | any($email_contains[]; . as $needle | ($ae_l | contains($needle)))
      )
      or ($c.author_name == $actor_name)
      or ($c.author_username == $actor_username)
    ))
  | map(
      .repo.name = ($repo_aliases[.repo.name] // .repo.name)
    )
' "$commits_file")"
event_commits_json="$(printf '%s\n' "$actor_events_json" | jq \
  --arg actor_name "$actor_name" \
  --arg actor_email "$actor_email" '
  map(select((.action_name // "") == "pushed to"))
  | map(select((.target_type // "") == "Project"))
  | map(select((.push_data.commit_to // "") | length > 0))
  | map({
      repo: {
        name: (
          (.target_title // "")
          | ascii_downcase
          | gsub("[^a-z0-9]+"; "-")
          | gsub("(^-+|-+$)"; "")
        )
      },
      sha: (.push_data.commit_to // ""),
      authored_at: (.created_at // ""),
      author_name: $actor_name,
      author_email: $actor_email,
      author_username: ($actor_email | split("@")[0]),
      subject: (.push_data.commit_title // ""),
      body: "",
      lines_added: 0,
      lines_deleted: 0
    })
  | map(select((.repo.name | length) > 0))
')"
commits_json="$(jq -n \
  --argjson git "$commits_json" \
  --argjson ev "$event_commits_json" \
  --argjson repo_aliases "$repo_aliases_json" '
  (($git + $ev) | unique_by(.sha))
  | map(.repo.name = ($repo_aliases[.repo.name] // .repo.name))
')"
warnings_json="$(jq -sc 'map(.message)' "$warnings_file")"

weekday_ru() {
  case "$1" in
    1) printf 'понедельник' ;;
    2) printf 'вторник' ;;
    3) printf 'среда' ;;
    4) printf 'четверг' ;;
    5) printf 'пятница' ;;
    6) printf 'суббота' ;;
    7) printf 'воскресенье' ;;
    *) printf 'день-недели-unknown' ;;
  esac
}

weekday_from_ru() {
  case "$1" in
    1) printf 'с понедельника' ;;
    2) printf 'со вторника' ;;
    3) printf 'со среды' ;;
    4) printf 'с четверга' ;;
    5) printf 'с пятницы' ;;
    6) printf 'с субботы' ;;
    7) printf 'с воскресенья' ;;
    *) printf 'с дня-недели-unknown' ;;
  esac
}

date_shift_local() {
  local shift_days="$1"
  if out="$(date -v-"${shift_days}"d +"%Y-%m-%d|%u" 2>/dev/null)"; then
    printf '%s\n' "$out"
  elif command -v gdate >/dev/null 2>&1; then
    gdate -d "${shift_days} days ago" +"%Y-%m-%d|%u"
  else
    fail "cannot build date mapping (need macOS date -v or gdate)"
  fi
}

date_mapping_file="${tmp_dir}/date_mapping.jsonl"
: > "$date_mapping_file"
for ((d = 0; d < DAYS_COUNT; d++)); do
  pair="$(date_shift_local "$d")"
  iso_date="${pair%%|*}"
  weekday_num="${pair##*|}"
  weekday_name_ru="$(weekday_ru "$weekday_num")"
  if (( d == 0 )); then
    relative_label="сегодня"
  elif (( d == 1 )); then
    relative_label="вчера"
  else
    relative_label="$weekday_name_ru"
  fi
  jq -nc \
    --arg iso_date "$iso_date" \
    --arg relative_label "$relative_label" \
    --arg weekday_name_ru "$weekday_name_ru" \
    --argjson weekday_num "$weekday_num" \
    --argjson days_ago "$d" \
    '{
      iso_date: $iso_date,
      relative_label: $relative_label,
      weekday_name_ru: $weekday_name_ru,
      weekday_num: $weekday_num,
      days_ago: $days_ago
    }' >> "$date_mapping_file"
done
date_mapping_json="$(jq -sc 'sort_by(.days_ago)' "$date_mapping_file")"
period_start_pair="$(date_shift_local "$((DAYS_COUNT - 1))")"
period_start_iso="${period_start_pair%%|*}"
period_start_weekday_num="${period_start_pair##*|}"
period_start_weekday_name_ru="$(weekday_ru "$period_start_weekday_num")"
period_from_phrase_ru="$(weekday_from_ru "$period_start_weekday_num")"
if (( DAYS_COUNT <= 1 )); then
  period_label_ru="сегодня"
elif (( DAYS_COUNT == 2 )); then
  period_label_ru="со вчера по сегодня"
else
  period_label_ru="${period_from_phrase_ru} по сегодня"
fi
date_period_json="$(jq -nc \
  --argjson days_count "$DAYS_COUNT" \
  --arg from_iso "$period_start_iso" \
  --arg to_iso "$(date +%Y-%m-%d)" \
  --arg from_weekday_name_ru "$period_start_weekday_name_ru" \
  --arg period_label_ru "$period_label_ru" \
  '{
    days_count: $days_count,
    from_iso: $from_iso,
    to_iso: $to_iso,
    from_weekday_name_ru: $from_weekday_name_ru,
    period_label_ru: $period_label_ru
  }')"

context_md_file="${CONTEXT_DIR}/context_${ts}.md"

{
  echo "# Standup Context (Raw)"
  echo
  echo "Generated (UTC): ${now_iso}"
  echo "Window (UTC): ${since_iso} .. ${now_iso} (${LOOKBACK_HOURS}h)"
  echo
  echo "## Actor Raw"
  echo
  echo '```json'
  printf '%s\n' "$actor_context_json" | jq '.'
  echo '```'
  echo
  echo "## Identity Mapping Raw"
  echo
  echo '```json'
  printf '%s\n' "$identity_mapping_json" | jq '.'
  echo '```'
  echo
  echo "## Date Mapping Raw"
  echo
  echo '```json'
  printf '%s\n' "$date_mapping_json" | jq '.'
  echo '```'
  echo
  echo "## Date Period Raw"
  echo
  echo '```json'
  printf '%s\n' "$date_period_json" | jq '.'
  echo '```'
  echo
  echo "## User Directory Raw"
  echo
  echo '```json'
  printf '%s\n' "$user_directory_json" | jq '.'
  echo '```'
  echo
  echo "## Panel Snapshot Raw"
  echo
  echo '```json'
  printf '%s\n' "$panel_payload_context" | jq '.'
  echo '```'
  echo
  echo "## Per-Issue Activity Raw (Window Filter Applied)"
  echo
  echo '```json'
  printf '%s\n' "$issues_enriched_json" | jq '
    map(select(
      ((.notes_in_window | length) > 0)
      or ((.label_events_in_window | length) > 0)
      or ((.state_events_in_window | length) > 0)
      or ((.assignee_events_in_window | length) > 0)
      or ((.external_events_in_window | length) > 0)
    ))
  '
  echo '```'
  echo
  echo "## Commits Raw (Window Filter Applied)"
  echo
  echo '```json'
  printf '%s\n' "$commits_json" | jq '.'
  echo '```'
  echo
  echo "## Deterministic Warnings Raw"
  echo
  echo '```json'
  printf '%s\n' "$deterministic_warnings_json" | jq '.'
  echo '```'
  echo
  echo "## Warnings Raw"
  echo
  echo '```json'
  printf '%s\n' "$warnings_json" | jq '.'
  echo '```'
} > "$context_md_file"

echo "context_md=${context_md_file}"
echo "replies_dir=${REPLIES_DIR}"
