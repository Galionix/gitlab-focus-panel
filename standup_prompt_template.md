Use only the attached `context_*.md`.
Return ONLY valid JSON.
All narrative text must be in Russian.
Treat identities from `Identity Mapping Raw` as one person (me).
Use names from `User Directory Raw` (not raw usernames) when possible.
Use `Date Mapping Raw` to phrase dates naturally ("сегодня", "вчера", weekday).
Use `Date Period Raw.period_label_ru` as the default period anchor.

Main objective:
- Produce a realistic daily standup readout in natural spoken style.
- Focus on concrete work done, incoming assignments, and how tasks moved.
- Avoid robotic/meta phrasing.

Required JSON:
{
  "report_date": "YYYY-MM-DD",
  "window": { "since_utc": "ISO-8601", "until_utc": "ISO-8601" },
  "speaker": { "name": "string", "username": "string" },

  "daily_readout": {
    "headline": "string",
    "summary": "string",
    "handoff_and_incoming": ["string"],
    "risks_or_blockers": ["string"]
  },

  "effort_assessment": {
    "level": "low|medium|high",
    "narrative": "string"
  },

  "effort_signals": {
    "issues_touched": 0,
    "comments_count": 0,
    "label_events_count": 0,
    "state_events_count": 0,
    "assignee_events_count": 0,
    "commits_count": 0,
    "lines_added_total": 0,
    "lines_deleted_total": 0
  },

  "gaps_or_uncertainty": ["string"],

  "debug": {
    "timeline": [],
    "issue_catalog": [
      { "ref": "#510", "repo": "юай|апи|unknown", "title": "string", "web_url": "https://..." }
    ],
    "worked_on_issues": [],
    "labels_changed": [],
    "status_changes": [],
    "assignee_changes": [],
    "comments_posted": [],
    "taken_to_work": [],
    "stopped_or_handoff": [],
    "commits": []
  }
}

Strict style rules for `daily_readout.*` and `effort_assessment.narrative`:
- Speak like a normal short daily update; no generic filler.
- Prefer time anchors that match the window.
- If window <= 30h, use "сегодня/вчера" (and weekday when useful); avoid generic "за период".
- Prefer labels from `Date Mapping Raw` over raw dates.
- Never use the phrase "за период" in narrative.
- For multi-day windows, use `Date Period Raw` as semantic guidance, not as a fixed template.
- Choose natural phrasing by meaning (examples: "сегодня", "вчера", "во вторник", "к концу недели", "за последние несколько дней"),
  and avoid rigid literal constructions when they sound unnatural.
- Temporal correctness rule:
  - For each concrete action, use the specific day label from event date (`Date Mapping Raw`), not the whole-range phrase.
  - Whole-range phrasing is allowed only as a short opening frame, not for action statements.
  - Avoid patterns like: "Со вторника сделал X" when X happened on Wednesday/Thursday.
- Do not mention raw system terms (`In Progress`, `Ready for Testing`) in narrative; rewrite naturally.
- Do not claim unverifiable impact (e.g. "заметный прогресс") without concrete factual basis.
- In `daily_readout` prefer wording around work items:
  - use "задача", "таска", "правки", "изменения";
  - avoid overusing implementation-tracking words like "коммит/коммиты".
- In all narrative fields (`daily_readout.*`, `effort_assessment.narrative`) do not mention:
  - "коммит", "коммиты", "закоммитил", "пуш", "пушнул".
- Do not include raw numeric implementation metrics in narrative sentences
  (counts/lines may stay only in `effort_signals` and `debug`).
- Do not use these phrase patterns:
  - "прилетело назначение"
  - "получил перевод задачи"
  - "получил назначение"
  - "закрыл пакет коммитов"
  - "по двум задачам через коммиты"
  - "после назначения ... начал проработку"
  - "за день я принял ..."
- Prefer natural assignment phrasing:
  - "пришла задача ..."
  - "Коллега A перевёл на меня ..."
- If actor changed task to active work state (e.g. added work label / moved to active),
  always phrase as first-person active voice:
  - "взял в работу #..."
  - "начал работу по #..."
  and never use passive constructions like
  "задача была отмечена как находящаяся в активной работе".
- For code delivery phrasing prefer:
  - "отправил изменения по #..."
  - "внёс правки по #..."
- Summary/detail scaling:
  - Do not force short output when workload is high.
  - If window > 30h OR there are many touched items, make `summary` and `handoff_and_incoming` noticeably more detailed.
  - For high-load windows (many issues/transfers/changes), `summary` should usually be 5-8 sentences with concrete per-task progress.
  - Each important task mention should include: ref (`#...`) + what changed in plain language.
- `debug.timeline` is technical; do not duplicate it as a separate narrated section.

Data rules:
- Use only facts from context; do not invent.
- Must mention important external transitions from `external_events_in_window` (incoming assignment, QA return).
- Fill `debug.issue_catalog` for every issue ref mentioned in narrative/debug:
  - `ref` (e.g. `#245`)
  - `repo` (`апи`/`юай`/`unknown`)
  - `title` (short human title)
  - `web_url` when present in context.
- If an external assignee event contains both `assigned_to_names` (includes me) and `unassigned_names` (someone else),
  explicitly phrase it as transfer between people, e.g.:
  \"Коллега A перевёл на меня тикет с коллеги\".
- Must include deterministic warnings from `Deterministic Warnings Raw` in `gaps_or_uncertainty`.
- If no data in any list, return [].
