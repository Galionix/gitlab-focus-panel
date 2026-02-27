# GitLab Focus Panel — Product Description

## Purpose

Дать постоянно доступный рабочий слой поверх macOS:

- видеть текущий объём задач (`in progress` и `assigned total`);
- открывать issue в один клик;
- быстро запускать ежедневный отчёт;
- быстро получать top suggestions, что брать в работу дальше.

## UX Flows (current)

1. **Panel (BTT WebView)**
- хедер: `In progress: N | Assigned total: M`
- список `in progress` issue
- click-through в issue
- блок `Show assigned`

2. **Daily flow**
- ввод `days` в хедере панели + Enter
- запускается daily pipeline
- открывается viewer на вкладке `Daily`

3. **Suggestions flow**
- ввод `N` (или `all`) в хедере панели + Enter
- запускается suggestions pipeline
- открывается viewer на вкладке `Suggestions`

## Suggestions scoring intent

Suggestions режим опирается на локальные сигналы и формирует shortlist до обращения к модели:

- влияние и срочность (включая due date);
- готовность к старту;
- риски зависимостей/волатильности;
- качество handoff/контекста;
- лейблы через subconfig весов.

Модель получает top candidates и превращает их в читаемые рекомендации (`что брать`, `почему`, `первые шаги`, `к кому идти`).

## Non-goals (current)

- автоматические мутации issue по suggestions
- GitHub provider
- standalone desktop app

## Planned

### QA handoff (not implemented)

- trigger: `Option+Click` по issue в панели
- действие:
  - assignee -> `@qa-user`
  - label -> `Ready for Testing`

### Ranking modes (future)

- `need-first`
- `easy-first`
- `hybrid`

## Assumptions

- `Ready for Testing` используется как label.
- локальные конфиги/токены хранятся вне git.
- label weights subconfig пересчитывается отдельным скриптом по требованию, а не на каждый suggestions run.
