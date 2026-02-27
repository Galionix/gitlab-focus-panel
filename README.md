# gitlab-focus-panel

Полупрозрачная плавающая панель для macOS (через BetterTouchTool), которая показывает ваши GitLab issue и даёт быстрые рабочие сценарии:

- переход в issue кликом;
- daily report generation;
- task suggestions generation (что брать в работу дальше).

## Features

- GitLab-only (`assigned to me`, `opened`).
- Счетчики:
  - `In progress` (по label, по умолчанию `in progress`)
  - `Assigned total` (все открытые assigned issue)
- Список issue (`max_items`) + click-through.
- Safe mode opener: открывает issue в новом `Google Chrome --app` окне.
- Daily pipeline:
  - сбор контекста;
  - отправка в OpenAI;
  - сохранение JSON ответа.
- Suggestions pipeline:
  - сбор контекста по assigned issue;
  - локальный скоринг;
  - top-N рекомендации через OpenAI;
  - сохранение JSON ответа.
- Standup Viewer с вкладками:
  - `Daily`
  - `Suggestions`

## Planned (not implemented)

- `Option+Click` handoff в QA:
  - assignee -> `@qa-user`
  - label -> `Ready for Testing`
- GitHub provider.

## Requirements

- macOS
- BetterTouchTool
- `bash`
- `curl`
- `jq`
- `python3`
- `OPENAI_API_KEY` (для daily/suggestions pipeline)

## Folder Layout

- `config/config.example.json` — пример конфигурации
- `scripts/validate_config.sh` — валидация конфига
- `scripts/fetch_gitlab_data.sh` — запрос к GitLab API и JSON payload для панели
- `scripts/render_panel_payload.sh` — рендер HTML для BTT WebView
- `scripts/safe_mode_start.sh` — запуск safe mode (локальный HTML + HTTP)
- `scripts/safe_mode_stop.sh` — остановка safe mode
- `scripts/safe_mode_server.py` — HTTP API/роуты для панели и viewer
- `scripts/collect_standup_context.sh` — сбор daily контекста
- `scripts/run_standup_pipeline.sh` — daily full pipeline
- `scripts/save_standup_reply.sh` — сохранение daily reply
- `scripts/collect_suggestions_context.sh` — сбор suggestions контекста + локальный скоринг
- `scripts/run_suggestions_pipeline.sh` — suggestions full pipeline
- `scripts/save_suggestions_reply.sh` — сохранение suggestions reply
- `scripts/fetch_label_weights_subconfig.sh` — генерация subconfig весов лейблов
- `standup_prompt_template.md` — prompt для daily
- `suggestions_prompt_template.md` — prompt для suggestions
- `standup_viewer.html` — viewer для daily/suggestions

## Setup

1. Скопируйте пример конфига:

```bash
cp /Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/config/config.example.json \
   /Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/config/config.local.json
```

2. Укажите в `config.local.json`:
- `private_token`
- `standup.commit_repos` (для daily commit контекста, если нужно)

3. Проверьте конфиг:

```bash
/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/scripts/validate_config.sh
```

4. (Рекомендуется) сгенерируйте subconfig весов лейблов:

```bash
/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/scripts/fetch_label_weights_subconfig.sh
```

Будет создан файл:

```text
/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/config/suggestions_label_weights.local.json
```

5. Если используете автозапуск через launchd:
- проверьте и при необходимости поправьте `WorkingDirectory` в [scripts/enable_autostart.sh](/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/scripts/enable_autostart.sh) под ваш локальный путь к репозиторию.

## Safe Mode (recommended)

1. Запустите safe mode:

```bash
/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/scripts/safe_mode_start.sh
```

2. В BTT WebView укажите URL:

```text
http://127.0.0.1:58119/panel.html
```

3. Остановить safe mode:

```bash
/Users/dmitry/Documents/projects/personal/utils/gitlab-focus-panel/scripts/safe_mode_stop.sh
```

## Panel Controls (WebView header)

В хедере панели есть 3 действия:

1. `days` input (число):
- Enter -> запускает daily pipeline (`/run-standup?days=N`)
- открывает viewer на вкладке Daily.

2. `N` input для suggestions:
- Enter -> запускает suggestions pipeline (`/run-suggestions?n=N|all`)
- открывает viewer на вкладке Suggestions.

3. refresh icon:
- обновляет данные панели (`/refresh`).

## Viewer

Страница:

```text
http://127.0.0.1:58119/standup
```

Поддерживает вкладки:

- `Daily` — файлы из `standup-local/replies`
- `Suggestions` — файлы из `sources/suggestions/replies`

Можно сразу открыть Suggestions вкладку:

```text
http://127.0.0.1:58119/standup?tab=suggestions
```

## Suggestions Context & Storage

Контексты suggestions:

- `sources/suggestions/context/context_YYYY-MM-DD_HH-MM-SS.md`

Ответы suggestions:

- `sources/suggestions/replies/reply_<context_stem>_<ts>.json`
- `sources/suggestions/replies/openai_raw_<context_stem>_<ts>.json`

Контекст содержит:

- top candidates для LLM;
- локальные сигналы скоринга;
- issue catalog;
- summary/watchouts;
- label weights source.

## API Endpoints (safe_mode_server)

- `GET /health`
- `GET /panel.html`
- `GET /refresh`
- `GET /open?url=...`
- `GET /run-standup?days=N`
- `GET /open-standup`
- `GET /api/standup/replies`
- `GET /api/standup/reply?file=...`
- `GET /run-suggestions?n=N|all`
- `GET /open-suggestions`
- `GET /api/suggestions/replies`
- `GET /api/suggestions/reply?file=...`
- `GET /standup` (viewer)

## Config Notes

- `private_token` — используется для GitLab API.
- `feed_token` — reserved на будущее (в текущих скриптах не используется).
- `qa_handoff.*` — reserved под будущий `Option+Click` handoff.
- `suggestions_label_weights.local.json` — отдельный локальный subconfig весов лейблов для suggestions scoring.

## Security Notes

- `config/config.local.json` не коммитится.
- `config/suggestions_label_weights.local.json` не коммитится.
- Не храните production токен в shell history.
