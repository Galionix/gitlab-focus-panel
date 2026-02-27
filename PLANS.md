## Feature Plan: `Task Suggestions` (next tasks to pick) on top of current GitLab Focus stack

### Summary
Добавляем второй аналитический модуль рядом с дейли: **подбор 1..N задач “что брать в работу дальше”** на основе `assigned to me`, с гибридным ранжированием (локальные метрики + LLM-объяснение), сохранением результата в JSON и просмотром в существующем viewer через отдельный таб.

Ключевые решения, зафиксированные по твоим ответам:
- источник: **только assigned to me**
- интеграция UI: **второй таб в текущем viewer**
- запуск: **через input + Enter** (как с днями)
- лимит: можно выводить хоть все assigned, но через input задаём N

---

## 1) Scope и поведение

### In scope (v1 suggestions)
1. Сбор расширенного контекста по всем `assigned_to_me` (открытым).
2. Вычисление локальных сигналов/метрик пригодности “взять сейчас”.
3. Генерация suggestions-JSON через отдельный prompt.
4. Сохранение JSON ответа в `sources/`.
5. Открытие существующего HTML viewer (с табами), который:
- по умолчанию открывает **последний suggestions reply** в табе Suggestions;
- позволяет выбрать любой suggestions файл из dropdown.

### Out of scope (этот этап)
1. Автомутация задач (из suggestions сразу менять assignee/labels).
2. Интеграция GitHub.
3. Изменение текущих модулей `tampermonkey` и рабочего daily-пайплайна, кроме безопасной интеграции в общий viewer/panel controls.

---

## 2) New/updated interfaces

### 2.1 Config additions (`config.local.json`)
Добавляем секцию:
```json
{
  "suggestions": {
    "model": "gpt-5.3-codex",
    "max_candidates_for_llm": 20,
    "default_top_n": 5,
    "max_top_n": 50
  }
}
```
Правила:
- `default_top_n` используется, если input пустой.
- если input = `all` (или `*`) — вернуть все candidates (после сортировки).
- числовой input ограничивается `1..max_top_n`.

### 2.2 New API endpoints in safe-mode server
1. `GET /run-suggestions?n=<N|all>`
- запускает full pipeline suggestions (collect + llm + save)
- возвращает `{ok, context_md, reply_json, raw_json, n_requested}`

2. `GET /api/suggestions/replies`
- список `reply_*.json` для suggestions

3. `GET /api/suggestions/reply?file=...`
- содержимое выбранного suggestions reply

4. `GET /open-suggestions`
- открывает viewer с query `?tab=suggestions`

### 2.3 JSON contract (LLM output) для suggestions
```json
{
  "generated_at_utc": "ISO-8601",
  "speaker": { "name": "string", "username": "string" },
  "n_requested": "number or \"all\"",
  "candidates_total": 0,
  "recommendations": [
    {
      "rank": 1,
      "issue": {
        "ref": "#510",
        "repo": "юай|апи|unknown",
        "title": "string",
        "web_url": "https://..."
      },
      "score_total": 0.0,
      "confidence": 0.0,
      "effort_band": "low|medium|high",
      "why_now": ["string"],
      "first_steps": ["string"],
      "who_to_ping": [
        { "name": "Коллега A", "username": "qa-user", "reason": "string" }
      ],
      "signals": {
        "repro_clarity": 0.0,
        "scope_risk": 0.0,
        "dependency_risk": 0.0,
        "context_readiness": 0.0
      }
    }
  ],
  "watchouts": ["string"],
  "debug": {
    "scoring_weights": {},
    "candidate_scores": []
  }
}
```

---

## 3) Pipeline design

### 3.1 Files (new)
1. `scripts/collect_suggestions_context.sh`
2. `scripts/run_suggestions_pipeline.sh`
3. `scripts/save_suggestions_reply.sh`
4. `suggestions_prompt_template.md`

### 3.2 Storage layout (gitignored `sources/`)
Новый модуль хранит только там:
- `sources/suggestions/context/context_YYYY-MM-DD_HH-MM-SS.md`
- `sources/suggestions/replies/reply_<context_stem>_<ts>.json`
- `sources/suggestions/replies/openai_raw_<context_stem>_<ts>.json`

(Текущий standup storage не ломаем.)

---

## 4) Context design (под suggestions)

### 4.1 Что собираем обязательно
По каждой assigned issue:
1. база: `iid`, `project_path`, `web_url`, `title`, `description` (без агрессивного сжатия)
2. кто создал (`author.id/username`)
3. текущие assignees (`id/username`)
4. labels (только names; без color-hex)
5. timestamps: `created_at`, `updated_at`
6. notes/comments (последние N, напр. до 30) с:
- `created_at`
- `author.id/username`
- `system`
- `body` (как есть, без жёсткого тримминга)
7. системные note-события по assignee/label/state из comments
8. resource events:
- `resource_label_events`
- `resource_state_events`
- `resource_milestone_events` (опц. v1 можно оставить в debug)
9. user directory/aliases (как уже сделано в daily)
10. минимальные project hints (repo alias, namespace)

### 4.2 Что не тащим в suggestions-контекст
- `avatar_url`
- label colors
- `_links`, `references`, `service_desk_*`, `imported*`, `moved_to_id`
- milestone/object-поля без влияния на выбор “что брать сейчас”
- статистики типа `upvotes/downvotes/merge_requests_count` (если не докажут пользу)

---

## 5) Scoring model (hybrid, decision-complete)

### 5.1 Локальные детерминированные сигналы (0..1)
Для каждого issue считаем:
1. `repro_clarity`
- + за наличие явных шагов воспроизведения/expected-actual/ошибок
- - если описание короткое/расплывчатое

2. `context_readiness`
- + если есть свежие комментарии с уточнениями
- + если недавно был handoff на тебя
- + если указан конкретный контакт (author/последний комментатор)

3. `scope_risk` (инвертируем в пользу low effort)
- выше риск при признаках широкого охвата (много подсистем, “refactor all”, большие неопределенности)
- ниже риск при локальном дефекте/точечном UI/API кейсе

4. `dependency_risk`
- выше при блокировках/ожидании других людей/внешних сервисов
- ниже если можно стартовать автономно

### 5.2 Локальный pre-score
`local_score = 0.35*repro_clarity + 0.30*context_readiness + 0.20*(1-scope_risk) + 0.15*(1-dependency_risk)`

### 5.3 Роль LLM
LLM получает:
- полный raw context
- локальные сигналы/score по всем candidates
- строгие инструкции не выдумывать факты

LLM делает:
1. финальную сортировку (разрешён мягкий rerank, но с объяснением)
2. формирует человекочитаемые `why_now`, `first_steps`, `who_to_ping`
3. ставит `confidence` на основе полноты данных

### 5.4 Scoring Expansion (детализация вычислений)

Дополнительные сигналы:
1. `impact_score`
2. `freshness_score`
3. `ownership_clarity`
4. `ready_to_start_score`
5. `dependency_wait_risk`
6. `volatility_risk`
7. `context_volume_penalty`
8. `handoff_quality`
9. `duplicate_or_unclear_risk`
10. `quick_win_pattern`

Формулы:

`priority_to_pick_now`:

`0.45*impact_score + 0.20*freshness_score + 0.15*ownership_clarity + 0.20*quick_win_pattern - 0.25*dependency_wait_risk - 0.20*volatility_risk - 0.20*duplicate_or_unclear_risk`

`effort_to_enter`:

`0.40*(1-ready_to_start_score) + 0.20*dependency_wait_risk + 0.15*volatility_risk + 0.15*context_volume_penalty + 0.10*(1-handoff_quality)`

Итог:

`score_total = 0.65*priority_to_pick_now + 0.35*(1-effort_to_enter)`

`confidence` строится на полноте данных (description/comments/events/owner/repro) с штрафами за высокую неясность (`duplicate_or_unclear_risk`) и перегруженный контекст без резюме (`context_volume_penalty`).

---

## 6) UI/UX changes

### 6.1 WebView panel
В header добавляем второй input:
- `N` (placeholder: `N`)
- Enter => `GET /run-suggestions?n=...`
- loading индикация используем ту же (уже существующую shimmer)

Текущий refresh и input days для standup остаются.

### 6.2 Viewer (`standup_viewer.html`)
Переделываем в двухтабовый режим:
1. Tab `Daily`
2. Tab `Suggestions`

Для Suggestions:
- dropdown показывает `sources/suggestions/replies/reply_*.json`
- автооткрытие самого нового suggestions файла
- рендер блоками: Top recommendations, why_now, first_steps, who_to_ping, watchouts, debug

Подсказки по `#issue` + кликабельные ссылки оставляем как в daily.

---

## 7) Prompt design (`suggestions_prompt_template.md`)
Требования:
1. русский язык
2. не палить “внутреннюю кухню” (без “мы посчитали score по метрикам” в явном тех-тоне)
3. фокус: что брать первым, почему это минимальный effort, с чего начать, к кому идти за уточнениями
4. для каждой рекомендации обязательно:
- короткий practical plan на первые шаги
- явный контакт (обычно author/последний активный участник), если есть
- confidence + что именно не хватает для повышения confidence
5. строгий JSON-only output

---

## 8) Acceptance tests

### 8.1 Collector
1. валидный конфиг -> context markdown создаётся в `sources/suggestions/context`
2. 401/429/timeout -> корректный error без падения сервера
3. assigned issues > 0 -> попадают в context все, без лишних “тяжёлых” полей
4. comments/events реально присутствуют в контексте

### 8.2 Pipeline
1. `/run-suggestions?n=5` -> создаёт `context + raw + reply`
2. `/run-suggestions?n=all` -> возвращает рекомендации по всем candidates (в разумном лимите max_top_n fallback)
3. JSON reply валиден по схеме

### 8.3 Viewer
1. таб Suggestions открывается и автоматически показывает newest файл
2. dropdown переключает файл
3. ссылки `#...` кликабельны и открываются корректно
4. ховер-подсказка показывает `repo + title`

### 8.4 Panel
1. Enter в input `N` запускает suggestions pipeline
2. loading отображается до завершения
3. после успеха открывается viewer в табе Suggestions в дефолтном браузере

---

## 9) Assumptions/defaults
1. suggestions v1 анализирует только `assigned_to_me` + `state=opened`
2. дефолт `N=5`, но поддерживается `all`
3. `repo_aliases` (`апи`/`юай`) используются в выводе и tooltip
4. итоговые файлы suggestions храним только в `sources/` (gitignored)
5. ежедневный модуль (standup) продолжает работать как есть, без миграции старых артефактов на этом шаге
